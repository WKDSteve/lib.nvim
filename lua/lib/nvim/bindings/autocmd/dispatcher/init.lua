---@module 'lib.nvim.bindings.autocmd.dispatcher'
--- Generic, event-agnostic autocmd dispatcher: one autocmd, many handlers.
---
--- Bundles N logically-related handlers behind a single `nvim_create_autocmd`,
--- keyed by a caller-supplied function of the event table (e.g. `ev.match`
--- for FileType — see `dispatcher.filetype` for that exact wrapper). What it
--- buys: uniform lazy-loading (a handler's `load` module is `require`d only
--- once its key actually matches), deterministic ordering via `priority`
--- (native autocmds fire in registration order, effectively arbitrary across
--- plugins), and a per-buffer `once` with no native equivalent
--- (`nvim_create_autocmd`'s own `once` is once-globally).
---
--- What it deliberately does NOT buy: raw speed. Neovim's autocmd dispatch is
--- C-side and already filters by event/pattern; this replaces that with one
--- autocmd that fires for every occurrence and does the matching in Lua, so
--- for a buffer with no registered handlers it does *more* work than native
--- autocmds would, not less. In practice the cost is dominated by entering Lua
--- at all, not by this module's own matching, and it breaks even against N
--- separate autocmds somewhere around 20 handlers. If every handler shares one
--- pattern, pass `opts.pattern`: the event is then filtered in C and a miss
--- costs what a native one does. Full benchmark table, method and caveats in
--- README.md.

require("lib.nvim.bindings.autocmd.dispatcher.@types")

local notify = require("lib.nvim.notify").create("[lib.nvim.bindings.autocmd.dispatcher]")
local lru = require("lib.lua.memo.lru")

--- How many concrete keys one dispatcher keeps a resolved handler list for.
---
--- The cache is keyed by whatever `opts.key` returns. For `ev.match` on FileType
--- that is a few dozen values at most, but nothing stops a caller keying on
--- `ev.file`, and an unbounded cache then grows with every file ever opened. It
--- is an LRU, so a busy key space keeps its hot keys and a cold one only costs
--- a re-resolve.
local RESOLVED_CACHE_MAX = 256

--- Longest error text one report shows, in bytes. A handler's error can carry
--- data it was handed (a decode error that quotes a whole buffer, say), and one
--- message of megabytes stalls the UI and is then held per registration as the
--- mute key. Cut, with the size of what was cut, so it stays recognisable.
local MAX_ERROR_TEXT = 4096

--- Mute key that stands for "a non-string error". Rendering a table is the
--- expensive part of reporting one (measured: 1.2 ms for a 200-row object, ~100
--- ms with a 2 MB string field in it) and a muted repeat would throw the result
--- away -- so all non-string errors of one registration count as one episode,
--- and only the first is rendered.
local NON_STRING = {}

---@internal
---@param text string
---@return string
local function clip(text)
  if #text <= MAX_ERROR_TEXT then
    return text
  end
  return ("%s\n... (%d more bytes)"):format(text:sub(1, MAX_ERROR_TEXT), #text - MAX_ERROR_TEXT)
end

local M = {}

-- `lib.nvim.bindings.autocmd` itself eagerly pulls this module in (`M.dispatcher =
-- ...`, mirroring how it already does for `augroup`), so requiring it back
-- at THIS file's top level would be a load-time cycle -- deferred to first
-- actual use (inside attach()) instead, by which point both modules have
-- finished loading.
---@return Lib.AutoCmd
local function get_autocmd()
  return require("lib.nvim.bindings.autocmd")
end

M.filetype = require("lib.lua.lazy").require("lib.nvim.bindings.autocmd.dispatcher.filetype")

--- Every dispatcher created in this session, in creation order.
---
--- A dispatcher collapses N handlers into ONE autocmd, so the autocmd registry
--- can only ever show one row for it -- and a generated table that says "one
--- autocmd on BufEnter" where ten features are listening is worse than no
--- table. `docs` reads this back to list the handlers underneath their
--- dispatcher, so collapsing them costs nothing in what the reader can see.
---@type Lib.Autocmd.Dispatcher.LiveEntry[]
local live = {}

---Every dispatcher created in this session, newest last.
---
---For `docs` and for `:checkhealth`-style introspection: what fans out from
---which autocmd, and which file registered each handler.
---@return Lib.Autocmd.Dispatcher.Entry[]
function M.registry()
  local out = {}
  for _, entry in ipairs(live) do
    out[#out + 1] = {
      name = entry.name,
      events = vim.deepcopy(entry.events),
      group = entry.group,
      attached = entry.handle.stats().attached,
      mode = entry.handle.stats().mode,
      handlers = entry.handle.handlers(),
    }
  end
  return out
end

--- Global default for `opts.dispatch`, read at every `attach()`.
---
--- `vim.g.lib_nvim_autocmd_dispatch = false` puts EVERY dispatcher into bypass
--- mode -- one plain autocmd per handler instead of one for all of them. Two
--- reasons it exists:
---
--- * **An escape hatch.** A dispatcher makes N features share one object. If
---   it misbehaves, the alternative used to be editing all N call sites. Now
---   it is a flag plus `reattach_all()`.
--- * **Checking the claim.** The README argues the shared dispatch costs a
---   flat ~30 us and that this should not decide anything. An argument you
---   cannot re-measure in your own config is one you have to take on faith.
---
--- Read at `attach()`, not at `new()`, so `detach()` -> flip -> `attach()`
--- switches a live dispatcher without rebuilding it.
---@return "dispatch"|"bypass"
local function resolve_mode(opts)
  if opts.dispatch ~= nil then
    return opts.dispatch == false and "bypass" or "dispatch"
  end
  if vim.g.lib_nvim_autocmd_dispatch == false then
    return "bypass"
  end
  return "dispatch"
end

---Re-attach every dispatcher that is currently attached.
---
---What makes the global switch usable: flipping `vim.g.lib_nvim_autocmd_dispatch`
---only takes effect at the next `attach()`, and nothing re-attaches on its own.
---Dispatchers that were never attached, or were explicitly detached, stay that
---way -- re-attaching those would turn something off back on behind the
---caller's back.
---@return integer reattached
function M.reattach_all()
  local n = 0
  for _, entry in ipairs(live) do
    if entry.handle.stats().attached then
      entry.handle.detach()
      entry.handle.attach()
      n = n + 1
    end
  end
  return n
end

---@internal
--- Where `register()` was called from, as `file:line`.
---
--- The same reasoning as in `lib.nvim.bindings.autocmd`: "something re-renders
--- the tree on BufEnter" is only half an answer without the file to open.
--- Level 3: getinfo -> this function -> handle.register -> the caller.
---@return string
local function caller_site()
  local info = debug.getinfo(3, "Sl")
  if not info then
    return "?"
  end
  local src = (info.source or "?"):gsub("^@", "")
  return ("%s:%d"):format(src, info.currentline or -1)
end

---@internal
--- Convert a glob-ish key pattern ("noice*") to an anchored Lua pattern.
---@param glob string
---@return string
local function glob_to_lua_pattern(glob)
  local escaped = glob:gsub("([%^%$%(%)%%%.%[%]%+%-%?])", "%%%1")
  escaped = escaped:gsub("%*", ".*")
  return "^" .. escaped .. "$"
end

--- Key pattern -> its anchored Lua pattern, or `false` for one without a `*`.
---
--- Filled lazily, once per distinct key. Bypass mode matches on every event for
--- every handler, so without this a glob key re-ran two `gsub`s and a concat each
--- time -- and the "is this a glob" `find` is a lookup now as well. Bounded by
--- the keys callers register, which are literals in their source, never by
--- event data.
---@type table<string, string|false>
local compiled_keys = {}

---@internal
--- Exact match is the fast, common path; `*` triggers glob matching.
---@param pattern string
---@param candidate string
---@return boolean
local function key_matches(pattern, candidate)
  if pattern == candidate then
    return true
  end
  local lua_pattern = compiled_keys[pattern]
  if lua_pattern == nil then
    lua_pattern = pattern:find("*", 1, true) and glob_to_lua_pattern(pattern) or false
    compiled_keys[pattern] = lua_pattern
  end
  return lua_pattern ~= false and candidate:match(lua_pattern) ~= nil
end

---@internal
--- Validate `register()`'s key argument, and copy it.
---
--- Keys are compared and searched as strings on every event. One that is not
--- only fails once an event reaches `resolve()` -- and then on every event, for
--- every key, since resolving walks all registrations: a single bad key takes
--- the whole dispatcher down, with an error from inside this file that names
--- nobody. Refusing it here points at the call that passed it.
---
--- `error(..., 3)` rather than `assert`: level 3 is the caller of `register()`
--- (1 = this function, 2 = `register`), so the first line of the message carries
--- THEIR file:line. A bare `assert` on LuaJIT prefixes the position of the assert
--- itself, i.e. a line in this file -- the very thing being fixed.
---
--- The list is copied so the caller cannot edit it into an invalid one (or,
--- unnoticed, into a different one) after the check.
---@param key_or_keys string|string[]
---@return string[]
local function checked_keys(key_or_keys)
  local given = type(key_or_keys) == "table" and key_or_keys or { key_or_keys }
  if #given == 0 then
    error("dispatcher.register: at least one key is required", 3)
  end

  local keys = {}
  for i = 1, #given do
    local key = given[i]
    if type(key) ~= "string" then
      error(("dispatcher.register: key #%d must be a string, got %s"):format(i, type(key)), 3)
    end
    keys[i] = key
  end
  return keys
end

---@param opts Lib.Autocmd.Dispatcher.Opts
---@return Lib.Autocmd.Dispatcher.Handle
function M.new(opts)
  assert(type(opts) == "table" and opts.event, "dispatcher.new: opts.event is required")
  assert(type(opts.key) == "function", "dispatcher.new: opts.key must be a function(ev)")

  ---@class Lib.Autocmd.Dispatcher.Registration
  ---@field keys string[]
  ---@field fn Lib.Autocmd.Dispatcher.HandlerFn
  ---@field priority integer
  ---@field once boolean
  ---@field id integer
  ---@field owner string|nil
  ---@field desc string|nil
  ---@field src string
  ---@field dead boolean|nil  # set by `unregister()`; an event already in flight skips it

  --- What this dispatcher is called in generated docs and introspection.
  local name = opts.name or opts.group or "dispatcher"

  --- Where this dispatcher was created, recorded onto the autocmds `attach()`
  --- makes. Without it they are attributed to this file -- and `docs` filters
  --- records by source, so the owning plugin's page would omit its own
  --- dispatcher, or refuse to render at all if the dispatcher is all it has.
  local created_at = caller_site()

  ---@type Lib.Autocmd.Dispatcher.Registration[]
  local registrations = {}
  local next_id = 0

  -- Resolved-and-sorted matches per concrete key, e.g. "lua" -> {reg1, reg2}.
  -- Dropped wholesale on every register()/unregister() so a repeated key (the
  -- common case -- the same filetype opened many times) is matched/sorted once,
  -- not per dispatch. At most RESOLVED_CACHE_MAX keys, least recently used out
  -- first: the key space is whatever the caller's `opts.key` returns.
  ---@type Lib.Memo.Lru
  local resolved_cache = lru.new(RESOLVED_CACHE_MAX)

  local function drop_resolved()
    resolved_cache = lru.new(RESOLVED_CACHE_MAX)
  end

  -- once-per-buffer tracking. Keyed by real bufnr (a number, not a
  -- GC-collectible value) rather than a weak table, which would silently do
  -- nothing here -- weak tables only reclaim table/userdata/function/thread
  -- keys, never numbers. Cleaned up explicitly on BufWipeout instead (see
  -- attach()).
  ---@type table<integer, table<integer, boolean>>
  local once_seen = {}

  -- Mute key of the last error reported per registration id -- its (clipped)
  -- text, or NON_STRING -- so a handler that fails on every event is reported
  -- once instead of on every event. Cleared when the handler next runs cleanly
  -- (a later failure is a new episode and is reported again), when its
  -- registration is dropped, and on `detach()` -- a re-attach is how the
  -- dispatcher is ruled in or out as the culprit, and an error still muted from
  -- before would look like the switch had fixed it.
  ---@type table<integer, string|table>
  local last_error = {}

  --- The single dispatch autocmd. `nil` in bypass mode.
  local autocmd_id = nil ---@type integer|nil
  --- Bypass mode: registration id -> its own autocmd id. Empty in dispatch mode.
  ---@type table<integer, integer>
  local per_handler = {}
  local cleanup_id = nil ---@type integer|nil
  --- Whichever mode `attach()` resolved. `nil` while detached.
  ---@type "dispatch"|"bypass"|nil
  local mode = nil

  ---@internal
  --- Does any of this registration's key patterns match the concrete key?
  ---@param reg Lib.Autocmd.Dispatcher.Registration
  ---@param concrete_key string
  ---@return boolean
  local function reg_matches(reg, concrete_key)
    for _, pat in ipairs(reg.keys) do
      if key_matches(pat, concrete_key) then
        return true
      end
    end
    return false
  end

  ---@internal
  ---@param concrete_key string
  ---@return Lib.Autocmd.Dispatcher.Registration[]
  local function resolve(concrete_key)
    local cached = resolved_cache:get(concrete_key)
    if cached then
      return cached
    end

    local matched = {}
    for _, reg in ipairs(registrations) do
      if reg_matches(reg, concrete_key) then
        matched[#matched + 1] = reg
      end
    end

    table.sort(matched, function(a, b)
      if a.priority ~= b.priority then
        return a.priority < b.priority
      end
      return a.id < b.id -- stable tiebreak: registration order
    end)

    resolved_cache:put(concrete_key, matched)
    return matched
  end

  ---@internal
  ---@param reg Lib.Autocmd.Dispatcher.Registration
  ---@param bufnr integer
  ---@return boolean
  local function should_run(reg, bufnr)
    if not reg.once then
      return true
    end
    local seen = once_seen[bufnr]
    if seen and seen[reg.id] then
      return false
    end
    once_seen[bufnr] = seen or {}
    once_seen[bufnr][reg.id] = true
    return true
  end

  ---@internal
  --- Run one handler so that a throw cannot take the rest of the event with it.
  ---
  --- Plain autocmds are independent: one that errors leaves its neighbours
  --- alone. Bundling them behind one autocmd would quietly give that up -- the
  --- loop in `attach()` would stop at the first throw, and a bug in one feature
  --- would silence every feature registered after it. So each call is its own
  --- pcall, reported with enough to find the culprit (owner, key, the
  --- `register()` call site).
  ---
  --- Reporting is muted per registration: the same error text is shown once,
  --- then hidden until the handler next runs cleanly. Without it isolation makes
  --- a broken handler on a hot event (`CursorMoved`, `TextChanged`) a
  --- notification storm, and with N broken handlers N storms -- measured at 600
  --- `vim.notify` calls for 3 failing handlers over 200 events.
  ---
  --- Reporting is also bounded and cannot break the loop it protects: the text
  --- is clipped, a table error is rendered once per episode, and a notifier that
  --- itself throws is retried from `vim.schedule`.
  ---
  --- Used by both modes, so bypass behaves like dispatch here.
  ---
  --- `once` is consumed BEFORE the call (see `should_run`): a once-handler that
  --- throws is not retried.
  ---@param reg Lib.Autocmd.Dispatcher.Registration
  ---@param ctx Lib.Autocmd.Dispatcher.Ctx
  ---@return nil
  local function run_isolated(reg, ctx)
    local ok, err = pcall(reg.fn, ctx)
    if ok then
      -- Read before write: assigning nil to an absent key still costs a hash
      -- insert, and this runs for every handler on every event.
      if last_error[reg.id] ~= nil then
        last_error[reg.id] = nil
      end
      return
    end

    -- Everything from here on must not throw: an exception out of this function
    -- leaves the dispatch loop, which is what the pcall above exists to prevent.
    --
    -- `error({ ... })` and `error(nil)` are legal, and on a PUC-Lua Neovim build
    -- `%s` raises for a table -- so a non-string value is turned into text with
    -- `vim.inspect` (which never runs user code, so it cannot throw either), and
    -- only once it is known to be shown.
    local episode = type(err) == "string" and clip(err) or NON_STRING
    if last_error[reg.id] == episode then
      return
    end
    last_error[reg.id] = episode
    local text = episode ~= NON_STRING and episode or clip(vim.inspect(err, { depth = 3 }))

    local message = ("%s: handler%s for %q failed (registered at %s; identical repeats are muted until it runs cleanly):\n%s"):format(
      name,
      reg.owner and (" of " .. tostring(reg.owner)) or "",
      tostring(ctx.key),
      reg.src,
      text
    )

    -- The notifier can throw as well: a UI plugin that cannot open a window
    -- while the text is locked, say. Try again from a context where it can work
    -- rather than lose the report -- or the rest of this event's handlers.
    if not pcall(notify.error, message) then
      vim.schedule(function()
        notify.error(message)
      end)
    end
  end

  ---@internal
  --- Registrations in dispatch order: priority, then registration id.
  ---@return Lib.Autocmd.Dispatcher.Registration[]
  local function sorted_regs()
    local out = {}
    for _, reg in ipairs(registrations) do
      out[#out + 1] = reg
    end
    table.sort(out, function(a, b)
      if a.priority ~= b.priority then
        return a.priority < b.priority
      end
      return a.id < b.id
    end)
    return out
  end

  ---@internal
  --- Bypass mode: give one registration its own plain autocmd.
  ---
  --- It still runs `opts.key(ev)` and matches in Lua -- the key is arbitrary
  --- Lua and generally cannot be expressed as an autocmd `pattern`. That means
  --- N handlers do the key work N times, which is exactly the shape this
  --- module replaced, and therefore the correct thing to measure against.
  ---
  --- `src` is the registration's own call site, so these show up in a
  --- generated bindings table attributed to the feature that owns them rather
  --- than to whoever built the dispatcher.
  ---@param reg Lib.Autocmd.Dispatcher.Registration
  ---@return integer autocmd_id
  local function create_bypass(reg)
    return get_autocmd().create(opts.event, function(ev)
      local concrete_key = opts.key(ev)
      if concrete_key == nil or not reg_matches(reg, concrete_key) then
        return
      end
      if not should_run(reg, ev.buf) then
        return
      end
      run_isolated(reg, {
        ev = ev,
        buf = ev.buf,
        key = concrete_key,
        -- Per matching handler here, once per event in dispatch mode. The one
        -- observable difference a caller with an expensive or side-effecting
        -- `context` has to know about.
        context = opts.context and opts.context(ev) or nil,
      })
    end, {
      group = opts.group,
      pattern = opts.pattern or "*",
      desc = reg.desc or ("%s handler: %s"):format(name, table.concat(reg.keys, ", ")),
      src = reg.src,
    })
  end

  local handle = {}

  --- Register one handler for one or more keys.
  ---
  --- `spec.owner` names whoever registered it, so it can be taken back out
  --- again with `unregister(owner)`; `spec.desc` is what the generated
  --- bindings table prints for it. Both are optional and both are worth
  --- giving: without an owner a handler can only ever be removed by tearing
  --- the whole dispatcher down, and without a desc the table says
  --- `_(no desc)_`.
  ---
  --- Throws if there is no key or one of them is not a string.
  ---@param key_or_keys string|string[]
  ---@param spec Lib.Autocmd.Dispatcher.Handler
  ---@return Lib.Autocmd.Dispatcher.Handle
  function handle.register(key_or_keys, spec)
    local keys = checked_keys(key_or_keys)

    local fn, priority, once, owner, desc
    if type(spec) == "function" then
      fn, priority, once = spec, 0, false
    else
      assert(
        type(spec) == "table" and type(spec.load) == "function",
        "dispatcher.register: handler must be a function or { load = fn }"
      )
      fn, priority, once = spec.load, spec.priority or 0, spec.once == true
      owner, desc = spec.owner, spec.desc
    end

    next_id = next_id + 1
    registrations[#registrations + 1] = {
      keys = keys,
      fn = fn,
      priority = priority,
      once = once,
      id = next_id,
      owner = owner,
      desc = desc,
      src = caller_site(),
    }
    drop_resolved() -- one new registration can change any key's resolution

    -- Bypass mode builds one autocmd per registration up front, so a handler
    -- that arrives after attach() needs its own here. Note that it lands at
    -- the END of the event's autocmd list whatever its `priority` says --
    -- native autocmds fire in creation order and there is no way to insert.
    -- Register before attach() if the order matters, which is what the
    -- setup/install lifecycle this module is built for already does.
    if mode == "bypass" then
      per_handler[registrations[#registrations].id] = create_bypass(registrations[#registrations])
    end

    return handle
  end

  --- Take every handler registered under `owner` back out again.
  ---
  --- Without this a shared dispatcher cannot be used by anything with a
  --- `setup()`/`teardown()` cycle. A plain autocmd is cleared by re-creating
  --- its augroup with `clear = true`, and that is exactly what a feature's
  --- idempotent re-setup relies on; handing the same handler to a shared
  --- dispatcher a second time would instead run it twice per event, and there
  --- would be no way to stop it short of `detach()`, which takes every other
  --- feature's handlers down with it.
  ---
  --- Also forgets the `once`-per-buffer bookkeeping for the removed handlers,
  --- so re-registering the same owner starts clean rather than inheriting
  --- "already ran" from the previous cycle.
  ---
  --- Safe to call from inside a handler: a handler removed while an event is
  --- being dispatched does not run in that event, as with a deleted autocmd.
  ---@param owner string
  ---@return integer removed  # how many registrations were dropped
  function handle.unregister(owner)
    assert(type(owner) == "string" and owner ~= "", "dispatcher.unregister: owner is required")

    local kept, dropped = {}, {}
    for _, reg in ipairs(registrations) do
      if reg.owner == owner then
        -- An event that is running right now holds a snapshot of its handler
        -- list, taken before this call; `dead` is how it finds out.
        reg.dead = true
        dropped[#dropped + 1] = reg.id
      else
        kept[#kept + 1] = reg
      end
    end

    if #dropped == 0 then
      return 0
    end

    registrations = kept
    drop_resolved()
    for _, seen in pairs(once_seen) do
      for _, id in ipairs(dropped) do
        seen[id] = nil
      end
    end
    for _, id in ipairs(dropped) do
      last_error[id] = nil
      if per_handler[id] then
        get_autocmd().delete(per_handler[id])
        per_handler[id] = nil
      end
    end

    return #dropped
  end

  --- Every handler currently registered, in dispatch order.
  ---
  --- What `docs` renders underneath the dispatcher's single autocmd, so
  --- collapsing N handlers into one autocmd does not cost the reader the list
  --- of what actually listens.
  ---@return Lib.Autocmd.Dispatcher.HandlerInfo[]
  function handle.handlers()
    local out = {}
    for _, reg in ipairs(registrations) do
      out[#out + 1] = {
        keys = vim.deepcopy(reg.keys),
        owner = reg.owner,
        desc = reg.desc,
        priority = reg.priority,
        once = reg.once,
        src = reg.src,
      }
    end
    table.sort(out, function(a, b)
      if a.priority ~= b.priority then
        return a.priority < b.priority
      end
      return (a.keys[1] or "") < (b.keys[1] or "")
    end)
    return out
  end

  --- Create the underlying autocmd(s). Idempotent -- a second call is a no-op.
  ---
  --- Resolves the mode here rather than in `new()`, so `detach()` -> flip
  --- `vim.g.lib_nvim_autocmd_dispatch` -> `attach()` switches a live
  --- dispatcher between one shared autocmd and one per handler.
  ---@return Lib.Autocmd.Dispatcher.Handle
  function handle.attach()
    if mode then
      return handle
    end

    local autocmd = get_autocmd()
    mode = resolve_mode(opts)

    if mode == "bypass" then
      -- Created in dispatch order: native autocmds fire in creation order, so
      -- this is the only point at which `priority` can be honoured at all.
      for _, reg in ipairs(sorted_regs()) do
        per_handler[reg.id] = create_bypass(reg)
      end
      cleanup_id = autocmd.create("BufWipeout", function(args)
        once_seen[args.buf] = nil
      end, {
        group = opts.group,
        pattern = "*",
        desc = ("Drop %s's once-per-buffer bookkeeping for a wiped buffer"):format(name),
        src = created_at,
      })
      return handle
    end

    autocmd_id = autocmd.create(opts.event, function(ev)
      local concrete_key = opts.key(ev)
      if concrete_key == nil then
        return
      end

      local matched = resolve(concrete_key)
      if #matched == 0 then
        return
      end

      local ctx_value = opts.context and opts.context(ev) or nil

      -- `matched` is a snapshot, and a handler can `register()` or
      -- `unregister()` while it runs. Native autocmds do the same thing there:
      -- one added mid-event waits for the next event, one removed mid-event is
      -- skipped (`dead`) rather than run once more.
      for _, reg in ipairs(matched) do
        if not reg.dead and should_run(reg, ev.buf) then
          run_isolated(reg, { ev = ev, buf = ev.buf, key = concrete_key, context = ctx_value })
        end
      end
    end, {
      group = opts.group,
      pattern = opts.pattern or "*",
      desc = opts.desc or ("Dispatch %s to its registered handlers"):format(name),
      src = created_at,
    })

    cleanup_id = autocmd.create("BufWipeout", function(args)
      once_seen[args.buf] = nil
    end, {
      group = opts.group,
      pattern = "*",
      desc = ("Drop %s's once-per-buffer bookkeeping for a wiped buffer"):format(name),
      src = created_at,
    })

    return handle
  end

  --- Remove the underlying autocmd(s). Idempotent; does not clear the
  --- registry -- a later attach() dispatches to the same handlers again.
  ---@return Lib.Autocmd.Dispatcher.Handle
  function handle.detach()
    -- `delete`, not `nvim_del_autocmd`: the latter leaves the record behind,
    -- so a detached dispatcher would go on being listed in the generated
    -- bindings table as if it still fired.
    local autocmd = get_autocmd()
    if autocmd_id then
      autocmd.delete(autocmd_id)
      autocmd_id = nil
    end
    for id, au_id in pairs(per_handler) do
      autocmd.delete(au_id)
      per_handler[id] = nil
    end
    if cleanup_id then
      autocmd.delete(cleanup_id)
      cleanup_id = nil
    end
    last_error = {}
    mode = nil
    return handle
  end

  --- Introspection: registered key count, handler count, and attach state.
  ---@return Lib.Autocmd.Dispatcher.Stats
  function handle.stats()
    local key_set = {}
    for _, reg in ipairs(registrations) do
      for _, k in ipairs(reg.keys) do
        key_set[k] = true
      end
    end

    return {
      total_keys = vim.tbl_count(key_set),
      total_handlers = #registrations,
      keys = vim.tbl_keys(key_set),
      attached = mode ~= nil,
      mode = mode,
      autocmds = autocmd_id and 1 or vim.tbl_count(per_handler),
      cached_keys = resolved_cache.size,
    }
  end

  live[#live + 1] = {
    name = name,
    events = vim.iter({ opts.event }):flatten():totable(),
    group = opts.group,
    handle = handle,
  }

  ---@type Lib.Autocmd.Dispatcher.Handle
  return handle
end

---@type Lib.Autocmd.Dispatcher
return M
