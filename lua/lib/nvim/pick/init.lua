---@module 'lib.nvim.pick'
---One way to pick, whichever engine answers: `select`, `files`/`grep`/`smart`, `list` with a live handle, `builtin`.
---
---A provider (pickers.nvim, an engine of the user's) registers itself with `register`. Without one the calls are
---answered by `lib.nvim.ui.kit` (`kit.select`, `kit.picker`) and `lib.nvim.fs.fast`, so a consumer never needs a
---`pcall(require, ...)` of its own. See README.md.
---
---Rules of the vocabulary: identity is the `key`, never the text; every open call ends with exactly one of
---`on_select`/`on_cancel` (`select`: one `on_choice`, `(nil, nil)` on a dismissal); processes take argv arrays.

require("lib.nvim.pick.@types")

local fallback = require("lib.nvim.pick.fallback")

local M = {}

---@return table  # lib.nvim.pick.engines, loaded by the first call that names an engine
local function engines()
  return require("lib.nvim.pick.engines")
end

---The one end of a call, for its `on_select` and its `on_cancel`. A second answer is not passed on: the user is told,
---because an engine can bring a list back that is over. A dismissal after the end is nothing to tell.
---@return fun(on_answer: function|nil): function answer
---@return fun(on_cancel: function|nil): function cancel
local function one_end()
  local ended = false
  local function answer(fn)
    return function(...)
      if ended then
        return require("lib.nvim.pick.engines.closing").answered_before()
      end
      ended = true
      if fn then
        fn(...)
      end
    end
  end
  local function cancel(fn)
    return function(...)
      if not ended then
        ended = true
        if fn then
          fn(...)
        end
      end
    end
  end
  return answer, cancel
end

---@type { name: string, provider: Lib.Pick.Provider }[]
local providers = {}

---The provider that answers: the one registered last.
---@return { name: string, provider: Lib.Pick.Provider }|nil
local function active()
  return providers[#providers]
end

---Register an engine as the provider (the latest registration answers). A provider table need only hold the
---functions it can serve; the rest goes to the fallback.
---@param name string
---@param provider Lib.Pick.Provider
---@return fun() unregister
function M.register(name, provider)
  assert(type(name) == "string" and name ~= "", "lib.nvim.pick.register: name must be a string")
  assert(type(provider) == "table", "lib.nvim.pick.register: provider must be a table")
  M.unregister(name)
  local entry = { name = name, provider = provider }
  providers[#providers + 1] = entry
  return function()
    for i, e in ipairs(providers) do
      if e == entry then
        table.remove(providers, i)
        return
      end
    end
  end
end

---@param name string
function M.unregister(name)
  for i = #providers, 1, -1 do
    if providers[i].name == name then
      table.remove(providers, i)
    end
  end
end

---The provider function for `op`, or nil.
---@param op string
---@return function|nil fn
local function served(op)
  local entry = active()
  if entry and type(entry.provider[op]) == "function" then
    return entry.provider[op]
  end
  return nil
end

---@param what string
---@param err any
local function warn(what, err)
  vim.schedule(function()
    vim.notify(
      ("lib.nvim.pick: provider %s failed (%s); using the fallback"):format(what, tostring(err)),
      vim.log.levels.WARN
    )
  end)
end

--- `vim.ui.select` contract: `on_choice(item, idx)` with the ORIGINAL item and its index, `(nil, nil)` on a
--- dismissal or an empty list; called exactly once. Equal texts stay apart (the index decides).
---
--- With `opts.engine` only that engine (or the first of an order that is there) answers. When none does, nothing
--- opens, `on_choice` is not called, and the result is `false` and the reason.
---@param items any[]
---@param opts? Lib.Pick.SelectOpts
---@param on_choice fun(item: any|nil, idx: integer|nil)
---@return boolean opened  always `true` without `opts.engine`
---@return string|nil reason
function M.select(items, opts, on_choice)
  opts = opts or {}
  local answer, cancel = one_end()
  local chosen = answer(on_choice)
  local dismissed = cancel(function()
    if on_choice then
      on_choice(nil, nil)
    end
  end)
  local function done(item, idx)
    if item == nil then
      return dismissed()
    end
    chosen(item, idx)
  end
  if opts.engine ~= nil then
    local entry = active()
    return engines().select(items, opts, done, entry and entry.provider)
  end
  local fn = served("select")
  if fn then
    local ok, err = pcall(fn, items, opts, done)
    if ok then
      return true
    end
    warn("select", err)
  end
  fallback.select(items, opts, done)
  return true
end

---@param op "files"|"grep"|"smart"
---@param opts? Lib.Pick.FilesOpts
local function find(op, opts)
  opts = vim.deepcopy(opts or {}, true)
  local answer, cancel = one_end()
  opts.on_select, opts.on_cancel = answer(opts.on_select), cancel(opts.on_cancel)
  local fn = served(op)
  if fn then
    local ok, err = pcall(fn, opts)
    if ok then
      return
    end
    warn(op, err)
  end
  -- `smart` is files without a provider: ranking by use needs an engine
  if op == "grep" then
    fallback.grep(opts)
  else
    fallback.files(opts)
  end
end

---@param opts? Lib.Pick.FilesOpts
function M.files(opts)
  find("files", opts)
end

---@param opts? Lib.Pick.FilesOpts
function M.grep(opts)
  find("grep", opts)
end

---@param opts? Lib.Pick.FilesOpts
function M.smart(opts)
  find("smart", opts)
end

---Give a handle of a provider everything the contract promises: a provider that cannot refresh an open picker
---gets a list that closes and reopens in the same place (cursor item and marks by key).
---@param provider_list_fn fun(opts: Lib.Pick.ListOpts): Lib.Pick.Handle|nil
---@param opts Lib.Pick.ListOpts
---@param move? Lib.Pick.Move
---@return Lib.Pick.Handle|nil
---@return string|nil reason  Why there is none, when the provider says so.
local function provider_list(provider_list_fn, opts, move)
  local generation = 0 -- a list that was replaced must not end the one that replaced it, however late it tells
  -- one showing of the list and its one end; `told`: by an answer or a dismissal, not by the caller
  local round = {} ---@type { ended?: boolean, told?: boolean }
  local done_with = false -- the caller has closed it, whether it was over or not
  local on_select, on_cancel = opts.on_select, opts.on_cancel
  ---@diagnostic disable-next-line: missing-fields
  local handle = {} ---@type Lib.Pick.Handle
  -- a float (a menu that opens the list) is gone by the time the list is there
  local origin = vim.api.nvim_get_current_win() ---@type integer|nil
  if vim.api.nvim_win_get_config(origin).relative ~= "" then
    origin = nil
  end
  local items = type(opts.items) == "table" and vim.list_slice(opts.items) or {}
  local title = opts.title
  local mode = opts.engine ~= nil and vim.api.nvim_get_mode().mode or nil

  ---`on_close` of the call, once for the round `r`.
  ---@param r { closed?: boolean }
  local function tidy(r)
    if r.closed or not opts.on_close then
      return
    end
    r.closed = true
    local ok, err = pcall(opts.on_close)
    if not ok then
      vim.notify("lib.nvim.pick: on_close failed: " .. tostring(err), vim.log.levels.WARN)
    end
  end

  ---The callbacks of the list `mine` for the round of now.
  ---@param mine integer
  ---@return { on_select: function, on_cancel: function }
  local function callbacks(mine)
    local r = round
    return {
      on_select = function(...)
        if r.ended or mine ~= generation then
          if r.told and mine == generation then
            require("lib.nvim.pick.engines.closing").answered_before()
          end
          return
        end
        r.ended, r.told = true, true
        tidy(r)
        if on_select then
          on_select(...)
        end
      end,
      on_cancel = function(...)
        if r.ended or mine ~= generation then
          return
        end
        r.ended, r.told = true, true
        tidy(r)
        if on_cancel then
          on_cancel(...)
        end
      end,
    }
  end

  local function build(open_opts)
    generation = generation + 1
    local mine = generation
    local o = vim.tbl_extend("force", opts, open_opts or {}, callbacks(mine))
    o.items = open_opts and open_opts.items or opts.items
    o.resumed = nil
    o.on_close = nil -- told here, once: the list of the provider must not tell it again
    if opts.on_close and opts.actions then
      o.actions = {}
      for name, action in pairs(opts.actions) do
        if type(action) == "table" and action.fn then
          local act = action
          o.actions[name] = vim.tbl_extend("force", act, {
            fn = function(sel, h)
              if act.close ~= false then
                tidy(round)
                return act.fn(sel, h)
              end
              -- the handle of this function, so that a `close()` in the action is told, too
              return act.fn(sel, handle)
            end,
          })
        else
          o.actions[name] = action
        end
      end
    end
    if opts.location then
      o.resumed = function()
        if done_with or mine ~= generation then
          return nil
        end
        if origin and not vim.api.nvim_win_is_valid(origin) then
          return nil, "the window this list was opened from is closed"
        end
        round = {}
        if move then
          move.again()
        end
        return callbacks(mine)
      end
    end
    return provider_list_fn(o)
  end

  local inner, why = build()
  if not inner then
    return nil, why
  end
  local streaming = type(opts.items) == "function"
  if streaming then
    items = {}
  end

  local function key_of(item)
    return opts.key and opts.key(item) or item
  end

  function handle.set_items(new_items, o)
    if opts.engine ~= nil and handle.is_closed() then
      return
    end
    items = vim.list_slice(new_items or {})
    if inner.set_items then
      return inner.set_items(items, o)
    end
    local cursor = o and o.cursor_key
    local marked_keys = {}
    if cursor == nil and inner.current then
      local current = inner.current()
      cursor = current ~= nil and key_of(current) or nil
    end
    if not (o and o.keep_marks == false) and inner.marked then
      for _, item in ipairs(inner.marked()) do
        marked_keys[#marked_keys + 1] = key_of(item)
      end
    end
    local typed = opts.engine ~= nil and inner.query and inner.query() or nil
    pcall(inner.close)
    local again = {
      items = items,
      title = title,
      cursor_key = cursor,
      marked_keys = marked_keys,
    }
    if typed then
      again.query = typed
    end
    if opts.engine == nil then
      inner = build(again)
      return
    end
    -- the engine that was asked for opened once and does not now: no other one takes over, the call is dismissed
    local ok, reopened, reason = engines().attempt(mode, build, again)
    inner = ok and reopened or nil
    if not inner and not round.ended then
      round.ended = true
      tidy(round)
      local text = "lib.nvim.pick: %s did not open the list again (%s)"
      vim.notify(text:format(opts.engine, tostring(ok and reason or reopened)), vim.log.levels.WARN)
      if on_cancel then
        on_cancel()
      end
    end
  end

  function handle.append(batch)
    if inner and inner.append then
      vim.list_extend(items, batch or {})
      return inner.append(batch)
    end
    local all = vim.list_slice(items)
    vim.list_extend(all, batch or {})
    handle.set_items(all)
  end

  function handle.done()
    if inner and inner.done then
      inner.done()
    end
  end

  function handle.set_title(t)
    title = t
    if inner and inner.set_title then
      inner.set_title(t)
    end
  end

  function handle.current()
    return inner and inner.current and inner.current() or nil
  end

  function handle.marked()
    return inner and inner.marked and inner.marked() or {}
  end

  function handle.refresh()
    if inner and inner.refresh then
      return inner.refresh()
    end
    handle.set_items(items, { keep_marks = true })
  end

  function handle.close()
    round.ended, done_with = true, true
    if inner then
      inner.close()
    end
    tidy(round)
  end

  function handle.is_closed()
    if inner and inner.is_closed then
      return inner.is_closed()
    end
    return round.ended == true
  end

  return handle
end

---The options with a `mark_key` only where it is to be bound, so that no engine has to ask: there are marks, it is a
---key a list can bind while it is typed in, and no action has it.
---@param opts Lib.Pick.ListOpts
---@return Lib.Pick.ListOpts
local function with_mark_key(opts)
  local key = opts.mark_key
  if key == nil then
    return opts
  end
  local bound = opts.marks ~= false
  if type(key) ~= "string" or not key:match("^<[^<>]+>$") then
    vim.notify(
      ("lib.nvim.pick: mark_key %s is no key for a list that is typed in"):format(vim.inspect(key)),
      vim.log.levels.WARN
    )
    bound = false
  end
  for _, action in pairs(bound and opts.actions or {}) do
    if type(action) == "table" and type(action.key) == "string" then
      bound = bound and vim.keycode(action.key) ~= vim.keycode(key)
    end
  end
  if bound then
    return opts
  end
  opts = vim.tbl_extend("force", {}, opts)
  opts.mark_key = nil
  return opts
end

---@param opts Lib.Pick.ListOpts
---@param move Lib.Pick.Move|nil
---@return Lib.Pick.Handle|nil
---@return string|nil reason
local function open_list(opts, move)
  if opts.location then
    opts = vim.tbl_extend("force", opts, {
      location = require("lib.nvim.pick.engines.place").bound(opts.location),
    })
  end
  if opts.engine ~= nil then
    local entry = active()
    return engines().list(opts, entry and entry.provider, function(list_fn, o)
      return provider_list(list_fn, o, move)
    end)
  end
  local fn = served("list")
  if fn then
    local ok, handle = pcall(provider_list, fn, opts, move)
    if ok and handle then
      return handle
    end
    if not ok then
      warn("list", handle)
    end
  end
  -- an end only once, here too
  local o = vim.tbl_extend("force", {}, opts)
  local ended = false
  o.on_select = function(...)
    if not ended then
      ended = true
      if opts.on_select then
        opts.on_select(...)
      end
    end
  end
  o.on_cancel = function()
    if not ended then
      ended = true
      if opts.on_cancel then
        opts.on_cancel()
      end
    end
  end
  return fallback.list(o)
end

--- A list of items with a handle: see `Lib.Pick.ListOpts` and `Lib.Pick.Handle`. Ends with `on_select` or
--- `on_cancel`, once.
---
--- With `opts.location` the engine previews the place of a row and opens it by its own keys for a split, a tab and
--- the quickfix list. Such a key is the one end of the call: `on_cancel(how)`.
---
--- With `opts.on_move` the caller is told the item under the cursor: when the list is there, and whenever it is
--- another one; nil when no row is left under it. It does not need a preview, nor room for one.
---
--- With `opts.engine` only that engine (or the first of an order that is there) answers. When none does, nothing
--- opens, no callback runs, and the result is `nil` and the reason.
---@param opts Lib.Pick.ListOpts
---@return Lib.Pick.Handle|nil
---@return string|nil reason
function M.list(opts)
  assert(type(opts) == "table", "lib.nvim.pick.list: opts must be a table")
  local move
  opts, move = require("lib.nvim.pick.move").follow(with_mark_key(opts))
  local handle, reason = open_list(opts, move)
  if move and handle then
    move.opened(handle)
  end
  return handle, reason
end

--- An engine's own picker by name (`git_branches`, `lsp_definitions`, ...) with a neutral confirm. Without a
--- provider that serves it, the names `buffers`, `recent`, `command_history` and `colorschemes` still work.
---@param name string
---@param opts? Lib.Pick.BuiltinOpts
---@return boolean opened
function M.builtin(name, opts)
  opts = opts or {}
  local answer, cancel = one_end()
  local o = vim.tbl_extend("force", {}, opts)
  if opts.on_confirm then
    o.on_confirm = answer(opts.on_confirm)
  end
  o.on_cancel = cancel(opts.on_cancel)
  local entry = active()
  if entry and type(entry.provider.builtin) == "function" then
    local serves = true
    if type(entry.provider.available) == "function" then
      local ok, there = pcall(entry.provider.available, "builtin:" .. name)
      serves = ok and there ~= false
    end
    if serves then
      local ok, opened = pcall(entry.provider.builtin, name, o)
      if ok and opened ~= false then
        return true
      end
      if not ok then
        warn("builtin", opened)
      end
    end
  end
  return fallback.builtin(name, o)
end

--- Without argument: the name of the engine that answers (`"kit"` when no provider is registered). With one:
--- whether `what` (`select`, `files`, `grep`, `smart`, `list`, `builtin`, `builtin:<name>`, or `location`,
--- `on_move`: that option of `list`) is served.
--- Quiet, never an error.
---Whether a list that is opened now has a window for its preview, so `preview(item, surface)` finds
---`surface.winid` and `surface.bufnr`. fzf-lua draws its preview outside the editor: there is none. Quiet.
---@param engine? Lib.Pick.Engine  Ask about this engine; without it the one that answers.
---@return boolean
function M.preview_window(engine)
  if engine then
    return engine ~= "fzf-lua" and engine ~= "ui_select"
  end
  local entry = active()
  if entry and type(entry.provider.available) == "function" then
    local ok, there = pcall(entry.provider.available, "preview_window")
    if ok then
      return there ~= false
    end
  end
  return true
end

---@param what? string
---@return string|boolean
function M.available(what)
  local entry = active()
  if what == nil then
    return entry and entry.name or "kit"
  end
  local ok, answer = pcall(function()
    if what == "location" or what == "on_move" then
      -- not asked with `available`: a provider that has never heard of it says yes to any name
      return not entry or type(entry.provider.list) ~= "function" or entry.provider[what] == true
    end
    local op, builtin_name = what:match("^(builtin):(.+)$")
    op = op or what
    if entry then
      local p = entry.provider
      if type(p.available) == "function" then
        if p.available(what) then
          return true
        end
      elseif type(p[op]) == "function" then
        return true
      end
    end
    if op == "builtin" and builtin_name then
      return fallback.has_builtin(builtin_name)
    end
    -- what the fallback serves
    return op == "select"
      or op == "files"
      or op == "smart"
      or op == "list"
      or op == "builtin"
      or (op == "grep" and vim.fn.executable("rg") == 1)
  end)
  return ok and answer == true
end

---The engines a provider may name as the one the user has chosen.
---@type table<string, true>
local NAMES = {
  telescope = true,
  ["fzf-lua"] = true,
  snacks = true,
  native = true,
  kit = true,
  ui_select = true,
}

---The engine the registered provider says the user has chosen; nil when there is no such answer.
---@return Lib.Pick.Engine|nil
local function chosen_engine()
  local entry = active()
  if not entry or type(entry.provider.engine) ~= "function" then
    return nil
  end
  local ok, name = pcall(entry.provider.engine)
  return ok and type(name) == "string" and NAMES[name] and name or nil
end

--- The order of a plugin whose engine is set to "auto": the engine the user has chosen for the provider (pickers.nvim)
--- in front of `order`. Without such an answer it is `order` as it is. Always a new list; quiet, never an error, and
--- nothing is loaded for it: only a provider that has registered itself is asked. It says nothing about the engine
--- being able to do what a list needs, so the names of `order` stay behind it.
---@param order Lib.Pick.Engine[]
---@param opts? Lib.Pick.AutoOpts
---@return Lib.Pick.Engine[]
function M.auto(order, opts)
  local name = chosen_engine()
  if name and opts and opts.listed and not vim.tbl_contains(order, name) then
    name = nil
  end
  local out = { name }
  for _, other in ipairs(order) do
    if other ~= name then
      out[#out + 1] = other
    end
  end
  return out
end

--- Whether an engine, or one of an order, answers `list` (default) or `select` when it is named as `engine`, and if
--- not, why. Opens nothing. A lib.nvim without this function ignores `engine`: ask for it before you pass one.
---@param engine Lib.Pick.Engine|Lib.Pick.Engine[]
---@param op? "list"|"select"
---@return boolean
---@return string|nil reason
function M.serves(engine, op)
  local entry = active()
  return engines().serves(engine, op or "list", entry and entry.provider)
end

M.testing = {
  ---A recording stand-in for a provider; see `Lib.Pick.Fake`.
  ---@return Lib.Pick.Fake
  fake = function()
    return require("lib.nvim.pick.fake").new(M)
  end,
}

--- A section for `:checkhealth <consumer>`.
---@param report? table  # `vim.health` (default) or anything with `start`/`ok`/`info`/`warn`
---@param consumer? string
---@param engine? Lib.Pick.Engine|Lib.Pick.Engine[]  The engines the consumer names, each with its state.
function M.health(report, consumer, engine)
  report = report or vim.health
  local title = consumer and (consumer .. ": picker") or "lib.nvim.pick"
  report.start(title)
  local entry = active()
  if entry then
    report.ok(("provider `%s` answers lib.nvim.pick"):format(entry.name))
    if not M.available("location") then
      report.info(
        ("provider `%s` does not know the places of rows (`location`): its lists have no preview, split or quickfix list from them; update it"):format(
          entry.name
        )
      )
    end
  else
    report.info("no provider registered; lib.nvim.ui.kit and lib.nvim.fs.fast answer")
  end
  for _, name in ipairs(type(engine) == "table" and engine or { engine }) do
    local there, why = M.serves(name)
    if there then
      report.ok(("engine `%s` can be used"):format(name))
    else
      report.info(("engine `%s` cannot be used: %s"):format(name, why))
    end
  end
  if vim.fn.executable("rg") == 1 then
    report.ok("`rg` found: grep works without a provider")
  else
    report.warn("`rg` not found: grep needs a provider or ripgrep")
  end
  local ok, fast = pcall(require, "lib.nvim.fs.fast")
  if ok and type(fast.tier) == "function" then
    local tier_ok, tier = pcall(fast.tier)
    report.info("file listing tier: " .. (tier_ok and tostring(tier) or "unknown"))
  end
end

return M
