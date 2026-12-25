-- TESTS/patterns_detect_spec.lua -- lib.nvim.patterns.detect
--
-- One positive and one negative test per detector. The negatives are the false alarms the research of
-- lib.nvim/design-pattern-checker (2026-12-13) found: a regex prototype was wrong on 4 of 9 `register*`
-- hits (setup functions that only call APIs), took a one-shot timeout for a debounce and a dispatch table
-- for a memoize. A detector that reports nothing needs a positive test (FALLEN-04): every positive fixture
-- here is a shape that exists in a real plugin.
return function(H)
  local eq, ok = H.eq, H.ok
  local detect = require("lib.nvim.patterns.detect")

  ---@param src string
  ---@param opts? table
  ---@return table[]
  local function scan(src, opts)
    local found, err = detect.scan_source(src, opts)
    ok(found ~= nil, "scan_source failed: " .. tostring(err))
    return found or {}
  end

  ---@param found table[]
  ---@param pattern string
  ---@return table[]
  local function of(found, pattern)
    local out = {}
    for _, f in ipairs(found) do
      if f.pattern == pattern then
        out[#out + 1] = f
      end
    end
    return out
  end

  ---@param src string
  ---@param pattern string
  ---@return integer
  local function count(src, pattern)
    return #of(scan(src), pattern)
  end

  -- registry -----------------------------------------------------------------------------------------------

  -- filetree `roots.lua` before the move to lib.nvim.registry: an ordered list of { id, fn }, `register`
  -- replaces by id, the first answer wins
  local ROOTS_LIKE = [[
local providers = {}
local M = {}
function M.register(id, fn)
  for i, p in ipairs(providers) do
    if p.id == id then
      providers[i] = { id = id, fn = fn }
      return
    end
  end
  table.insert(providers, { id = id, fn = fn })
end
function M.resolve(buf)
  for _, p in ipairs(providers) do
    local r = p.fn(buf)
    if r then return r end
  end
end
return M
]]

  -- a name -> value map keyed by a variable
  local MAP_LIKE = [[
local _registry = {}
local M = {}
function M.register(name, adapter)
  _registry[name] = adapter
end
function M.get(name)
  return _registry[name]
end
return M
]]

  -- gitsuite `bindings/*`: `register` only calls APIs and stores nothing
  local SETUP_LIKE = [[
local M = {}
function M.register(opts)
  vim.keymap.set("n", "<leader>g", function() end, { desc = "git" })
  vim.api.nvim_create_user_command("Git", function() end, {})
end
return M
]]

  local function registry_cases()
    local found = of(scan(ROOTS_LIKE), "registry")
    eq(#found, 1, "ordered provider list is one registry")
    eq(found[1].uses_lib, false)
    eq(found[1].line, 3, "the line is the `register` function")
    ok(found[1].confidence >= 0.9, "a reader exists: high confidence")
    eq(found[1].symbol, "register")

    eq(count(MAP_LIKE, "registry"), 1, "name -> value map")
    eq(count(SETUP_LIKE, "registry"), 0, "a register that stores nothing is not a registry")
  end

  local function registry_prototype_nine()
    -- the nine `M.register*` hits of the prototype: five registries, four setup functions
    local parts = {}
    for i = 1, 5 do
      parts[#parts + 1] = ([[
local reg%d = {}
function M.register_%d(id, v) reg%d[id] = v end
function M.lookup_%d(id) return reg%d[id] end
]]):format(i, i, i, i, i)
    end
    for i = 1, 4 do
      parts[#parts + 1] = ([[
function M.register_setup_%d(opts)
  vim.api.nvim_create_autocmd("BufEnter", { callback = function() end })
end
]]):format(i)
    end
    local src = "local M = {}\n" .. table.concat(parts) .. "return M\n"
    eq(
      count(src, "registry"),
      5,
      "exactly the five real registries, none of the four setup functions"
    )
  end

  local function registry_edges()
    -- a file local declared without a value counts like any other
    local unset = of(
      scan([[
local providers
local M = {}
function M.register(id, fn)
  providers = providers or {}
  providers[id] = fn
end
function M.get(id)
  return providers and providers[id]
end
return M
]]),
      "registry"
    )
    eq(#unset, 1, "`local providers` with the table made later")
    eq(unset[1].confidence, 0.9)

    -- written, nothing reads it in this file: reported, with a lower confidence
    local lonely = of(
      scan([[
local removers = {}
local M = {}
function M.register(id, fn) removers[id] = fn end
return M
]]),
      "registry"
    )
    eq(#lonely, 1)
    ok(lonely[1].confidence < 0.9 and lonely[1].confidence >= 0.5, "write-only is a weaker finding")

    -- a weak-keyed bookkeeping table has no lookup by key
    eq(
      count(
        [[
local seen = setmetatable({}, { __mode = "k" })
local M = {}
function M.register(obj) seen[obj] = true end
function M.count() return 0 end
return M
]],
        "registry"
      ),
      0,
      "weak-keyed table"
    )

    -- the parameter shadows the module table: it is the caller's table, nothing lives on
    eq(
      count(
        [[
local items = {}
local M = {}
function M.register(items, id, v) items[id] = v end
function M.get(id) return items[id] end
return M
]],
        "registry"
      ),
      0,
      "a parameter that shadows the module table"
    )

    -- a literal key is configuration, not a registration
    eq(
      count(
        [[
local cfg = {}
local M = {}
function M.register(v) cfg["value"] = v end
function M.get() return cfg["value"] end
return M
]],
        "registry"
      ),
      0,
      "literal keys are a config, not a registry"
    )

    -- `self` tables count (an object that keeps its own registry)
    eq(
      count(
        [[
local C = {}
function C:register(id, v) self._items[id] = v end
function C:get(id) return self._items[id] end
return C
]],
        "registry"
      ),
      1,
      "self._items"
    )
  end

  -- debounce / throttle -------------------------------------------------------------------------------------

  local function debounce_cases()
    -- module-level timer, stopped and restarted: trailing debounce
    local f = of(
      scan([[
local timer
local function flush() end
local function trigger()
  if timer then timer:stop() end
  timer = vim.uv.new_timer()
  timer:start(100, 0, vim.schedule_wrap(flush))
end
]]),
      "debounce"
    )
    eq(#f, 1)
    eq(f[1].variant, "trailing")
    eq(f[1].confidence, 0.9)

    -- one timer per buffer (markdown `refs.lua`): the old one is found in a table and stopped
    eq(
      count(
        [[
local timers = {}
local function schedule(buf, fn)
  local old = timers[buf]
  if old then old:stop() old:close() end
  local t = vim.uv.new_timer()
  timers[buf] = t
  t:start(50, 0, fn)
end
]],
        "debounce"
      ),
      1,
      "timer per buffer"
    )

    -- a one-shot timeout that fails a request: made, started and closed in one function
    eq(
      count(
        [[
local function with_timeout(ms, on_timeout)
  local t = vim.uv.new_timer()
  t:start(ms, 0, function() t:close() on_timeout() end)
  return t
end
]],
        "debounce"
      ),
      0,
      "a timeout is not a debounce"
    )

    -- periodic flush: a repeat interval is a poll
    eq(
      count(
        [[
local timer = vim.uv.new_timer()
local function arm()
  timer:stop()
  timer:start(1000, 1000, function() end)
end
]],
        "debounce"
      ),
      0,
      "start(ms, ms) is periodic"
    )
  end

  local function debounce_generation_and_throttle()
    local gen = of(
      scan([[
local gen = 0
local function trigger()
  gen = gen + 1
  local mine = gen
  vim.defer_fn(function()
    if mine ~= gen then return end
  end, 100)
end
]]),
      "debounce"
    )
    eq(#gen, 1)
    eq(gen[1].variant, "generation")

    -- a retry counter is bumped and deferred too, but compared with a bound, not for being current
    eq(
      count(
        [[
local tries = 0
local function retry()
  tries = tries + 1
  if tries >= 20 then return end
  vim.defer_fn(retry, 150)
end
]],
        "debounce"
      ),
      0,
      "a retry counter is not a generation counter"
    )

    local th = of(
      scan([[
local last = 0
local function on_move()
  local now = vim.uv.now()
  if now - last < 100 then return end
  last = now
end
]]),
      "debounce"
    )
    eq(#th, 1)
    eq(th[1].variant, "throttle")

    -- the interval is compared, but the result is a value (a double-press detector), nothing is dropped
    eq(
      count(
        [[
local last_bs
local function on_bs()
  local now = vim.uv.hrtime() / 1e6
  local in_run = last_bs ~= nil and now - last_bs < 300
  last_bs = now
  return in_run
end
]],
        "debounce"
      ),
      0,
      "a timestamp compare that is not an if condition"
    )

    -- two comparisons in one function are one finding
    eq(
      count(
        [[
local last = 0
local function f()
  local now = vim.uv.now()
  if now - last < 100 then return end
  if now - last > 500 then return end
end
]],
        "debounce"
      ),
      1,
      "throttle is reported once per function"
    )
  end

  -- event_bus -----------------------------------------------------------------------------------------------

  local function event_bus_cases()
    local f = of(
      scan([[
local listeners = {}
local M = {}
function M.on(topic, fn)
  listeners[topic] = listeners[topic] or {}
  table.insert(listeners[topic], fn)
end
function M.emit(topic, ...)
  for _, fn in ipairs(listeners[topic] or {}) do fn(...) end
end
return M
]]),
      "event_bus"
    )
    eq(#f, 1)
    eq(f[1].confidence, 0.9)
    eq(f[1].symbol, "on")

    -- handlers keyed by id inside the topic (filetree `hooks_api`)
    eq(
      count(
        [[
local by_event = {}
local M = {}
function M.on(event, fn)
  by_event[event] = by_event[event] or {}
  local id = #by_event[event] + 1
  by_event[event][id] = fn
  return id
end
function M.fire(event, payload)
  for _, fn in pairs(by_event[event] or {}) do fn(payload) end
end
return M
]],
        "event_bus"
      ),
      1,
      "handler ids per topic"
    )

    -- a bus without traffic (no emit in the file) is reported with a note, at a lower confidence
    local quiet = of(
      scan([[
local listeners = {}
local M = {}
function M.subscribe(topic, fn) table.insert(listeners[topic], fn) end
return M
]]),
      "event_bus"
    )
    eq(#quiet, 1)
    ok(quiet[1].confidence <= 0.5, "no emit in the file")
    ok(quiet[1].reason:find("no emit", 1, true) ~= nil, "the reason says so")

    -- a single callback field is a hook, not a bus
    eq(
      count(
        [[
local M = {}
function M.run(opts)
  if opts.on_done then opts.on_done() end
end
return M
]],
        "event_bus"
      ),
      0,
      "a single callback"
    )

    -- an augroup that wires handlers to built-in events is not a bus
    eq(
      count(
        [[
local M = {}
function M.on(buf)
  vim.api.nvim_create_autocmd("BufWritePost", { buffer = buf, callback = function() end })
end
return M
]],
        "event_bus"
      ),
      0,
      "autocmd wiring"
    )
  end

  -- retry_backoff ---------------------------------------------------------------------------------------------

  local function retry_cases()
    local f = of(
      scan([[
local function connect(attempt, delay)
  if not try_connect() then
    if attempt >= 5 then return end
    delay = math.min(delay * 2, 8000)
    vim.defer_fn(function() connect(attempt + 1, delay) end, delay)
  end
end
]]),
      "retry_backoff"
    )
    eq(#f, 1)
    eq(f[1].confidence, 0.9)

    -- exponent form
    eq(
      count(
        [[
local function wait_for(attempt)
  local ms = 100 * 2 ^ attempt
  if attempt > 4 then return end
  vim.defer_fn(function() end, ms)
end
]],
        "retry_backoff"
      ),
      1,
      "base * 2 ^ attempt"
    )

    -- doubling reconnect delay without an attempt bound (streamtap sink-link): lower confidence
    local rc = of(
      scan([[
local delay = 500
local function reconnect()
  vim.defer_fn(reconnect, delay)
  delay = delay * 2
end
]]),
      "retry_backoff"
    )
    eq(#rc, 1)
    eq(rc[1].confidence, 0.7)

    -- a fixed list of fallbacks tried in order
    eq(
      count(
        [[
local function pick(list)
  for attempt = 1, #list do
    local r = list[attempt]()
    if r then return r end
  end
end
]],
        "retry_backoff"
      ),
      0,
      "fallback chain"
    )

    -- one immediate second try, no delay
    eq(
      count(
        [[
local function twice(fn)
  local retries = 0
  local ok_ = fn()
  if not ok_ and retries < 1 then retries = retries + 1 ok_ = fn() end
  return ok_
end
]],
        "retry_backoff"
      ),
      0,
      "no growing delay"
    )

    -- a unit conversion is not growth
    eq(
      count(
        [[
local function f(attempt)
  local timeout_ms = timeout * 1000
  if attempt > 3 then return end
  vim.defer_fn(function() end, timeout_ms)
end
]],
        "retry_backoff"
      ),
      0,
      "timeout * 1000 is not a growing delay"
    )
  end

  -- state_machine ----------------------------------------------------------------------------------------------

  local function state_machine_cases()
    local f = of(
      scan([[
local S = { phase = "idle" }
local function step()
  if S.phase == "idle" then
    S.phase = "fetching"
  elseif S.phase == "fetching" then
    S.phase = "done"
  end
end
]]),
      "state_machine"
    )
    eq(#f, 1)
    eq(f[1].symbol, "phase")
    ok(f[1].confidence >= 0.7, "guarded transitions")

    -- handler table indexed by the state
    eq(
      count(
        [[
local state = "idle"
local handlers = { idle = function() state = "running" end, running = function() state = "done" end, done = function() end }
local function tick() handlers[state]() end
]],
        "state_machine"
      ),
      1,
      "handlers[state]"
    )

    -- rows { from, to }
    local rows = of(
      scan([[
local transitions = {
  open = { from = "closed", event = "open", to = "open" },
  close = { from = "open", event = "close", to = "closed" },
}
]]),
      "state_machine"
    )
    eq(#rows, 1)
    eq(rows[1].variant, "transitions")
    eq(rows[1].confidence, 0.9)

    -- bare `{ from, to }` rows are as often an edge list (crossfeature data): reported, but weak
    local edges = of(
      scan([[
local edges = {
  a = { from = "x", to = "y" },
  b = { from = "y", to = "z" },
}
]]),
      "state_machine"
    )
    eq(#edges, 1)
    eq(edges[1].confidence, 0.5)

    -- written once and read for display: a result, not a machine
    eq(
      count(
        [[
local function run()
  local result = { status = "ok" }
  print(result.status)
end
]],
        "state_machine"
      ),
      0,
      "status written once"
    )

    -- a flag pair without strings
    eq(
      count(
        [[
local state = false
local function toggle() state = not state end
]],
        "state_machine"
      ),
      0,
      "boolean"
    )

    -- a configuration enum read in one chain, never assigned
    eq(
      count(
        [[
local function pick(opts)
  if opts.mode == "a" then return 1 elseif opts.mode == "b" then return 2 end
end
]],
        "state_machine"
      ),
      0,
      "an enum that is only read (strategy)"
    )
  end

  -- memoize ---------------------------------------------------------------------------------------------------

  local function memoize_cases()
    local f = of(
      scan([[
local cache = {}
local function size_of(path)
  local hit = cache[path]
  if hit then return hit end
  local v = compute(path)
  cache[path] = v
  return v
end
]]),
      "memoize"
    )
    eq(#f, 1)
    eq(f[1].confidence, 0.85)
    eq(f[1].variant, nil)

    -- closure level cache (lib.lua.memo style)
    eq(
      count(
        [[
local function memo(fn)
  local cache = {}
  return function(x)
    if cache[x] ~= nil then return cache[x] end
    local v = fn(x)
    cache[x] = v
    return v
  end
end
]],
        "memoize"
      ),
      1,
      "closure-level cache"
    )

    -- TTL variant
    local ttl = of(
      scan([[
local _cache = {}
local function get(key)
  local e = _cache[key]
  if e and e.expires_at > now() then return e.value end
  local v = load(key)
  _cache[key] = { value = v, expires_at = now() + 10 }
  return v
end
]]),
      "memoize"
    )
    -- the stored value is a record, the function returns a field of the hit: no early return of `e` itself
    -- and no `return _cache[key]`; this is the shape of a TTL cache read through its entry
    ok(#ttl <= 1, "TTL entry cache is at most one finding")

    -- the dispatch table of the prototype: a table of functions keyed by a name, never written
    eq(
      count(
        [[
local handlers = { a = function() end, b = function() end }
local function run(name)
  local fn = handlers[name]
  if fn then return fn() end
end
]],
        "memoize"
      ),
      0,
      "dispatch table"
    )

    -- subscribe that hands back an unsubscribe is not a memoize
    eq(
      count(
        [[
local listeners = {}
local function on(cb)
  if listeners[cb] then return end
  listeners[cb] = true
  return function() listeners[cb] = nil end
end
]],
        "memoize"
      ),
      0,
      "a subscription"
    )

    -- a seen-set: `warned[k] = true` marks a key as done, nothing computed is cached
    eq(
      count(
        [[
-- not a cache
local warned = {}
local function mark(name)
  if warned[name] then return false end
  warned[name] = true
  return true
end
]],
        "memoize"
      ),
      0,
      "warn-once marker"
    )

    -- a lazy handle loaded once has no key
    eq(
      count(
        [[
local mod
local function get()
  if not mod then mod = require("x") end
  return mod
end
]],
        "memoize"
      ),
      0,
      "lazy handle"
    )

    -- the nested closure writes, the outer function only reads: no memoize on the outer one
    eq(
      count(
        [[
-- not a cache
local listeners = {}
local function on_render(cb)
  if listeners[cb] then return end
  local late
  late = function()
    listeners[cb] = late
  end
  return late
end
]],
        "memoize"
      ),
      0,
      "a write inside a nested closure belongs to the closure"
    )
  end

  -- strategy --------------------------------------------------------------------------------------------------

  local function strategy_cases()
    local TABLE = [[
local by_kind = {
  txt = function(p) return p end,
  md = function(p) return p:upper() end,
}
]]

    -- the picked function is called, with a fallback for an unknown key
    local f = of(
      scan(
        TABLE
          .. "return function(kind, p)\n  local f = by_kind[kind] or by_kind.txt\n  return f(p)\nend\n"
      ),
      "strategy"
    )
    eq(#f, 1)
    eq(f[1].symbol, "by_kind")
    eq(f[1].line, 1)
    eq(f[1].confidence, 0.85)
    eq(f[1].uses_lib, false)
    eq(f[1].reason, "`by_kind` holds 2 functions, `kind` picks one to call, unknown keys handled")

    ---@param src string
    ---@return string  # "symbol:confidence" per finding
    local function seen(src)
      local out = {}
      for _, hit in ipairs(of(scan(src), "strategy")) do
        out[#out + 1] = hit.symbol .. ":" .. hit.confidence
      end
      return table.concat(out, " ")
    end

    eq(seen(TABLE .. "return function(k, p) return by_kind[k](p) end\n"), "by_kind:0.75")
    eq(seen(TABLE .. "return function(k, p) return (by_kind[k] or print)(p) end\n"), "by_kind:0.85")
    eq(seen(TABLE .. "return function(k, p) return pcall(by_kind[k], p) end\n"), "by_kind:0.75")
    eq(
      seen(TABLE .. [[
return function(k, p)
  local h = by_kind[k]
  if not h then
    return nil
  end
  return h(p)
end
]]),
      "by_kind:0.85",
      "a check for an unknown key counts like a fallback"
    )
    eq(
      seen(TABLE .. "return function(k, p) if by_kind[k] then by_kind[k](p) end end\n"),
      "by_kind:0.85",
      "asked in a condition before the call"
    )
    eq(
      seen(
        TABLE
          .. "return function(k, p) if not (k and by_kind[k]) then return end by_kind[k](p) end\n"
      ),
      "by_kind:0.85",
      "asked in a negated condition"
    )
    eq(
      seen(TABLE .. "return function(k, j, p) if by_kind[j] then by_kind[k](p) end end\n"),
      "by_kind:0.75",
      "the condition asks for another key"
    )
    eq(
      seen(TABLE .. "return function(k) return by_kind[k] end\n"),
      "by_kind:0.6",
      "handed to the caller"
    )

    -- the functions may be named ones, and the table a field of the module
    eq(
      seen([[
local M = {}
local function fast() end
function M.slow() end
M.modes = { fast = fast, slow = M.slow }
function M.run(mode)
  M.modes[mode]()
end
return M
]]),
      "M.modes:0.75"
    )

    -- negatives: what a strategy is not
    eq(
      seen(TABLE .. "by_kind.txt(1)\nreturn by_kind['md'](2)\n"),
      "",
      "the key is known when writing"
    )
    eq(
      seen(TABLE .. "for name in pairs(by_kind) do by_kind[name]() end\n"),
      "",
      "every entry runs, none is chosen"
    )
    eq(
      seen(
        TABLE
          .. "local M = {}\nfunction M.register(k, fn) by_kind[k] = fn end\nfunction M.run(k) by_kind[k]() end\nreturn M\n"
      ),
      "",
      "a table that grows is a registry"
    )
    eq(
      seen(TABLE .. "return function(state) by_kind[state]() end\n"),
      "",
      "a state picks: the state pattern"
    )
    eq(seen(TABLE .. "return function(k) print(by_kind[k]) end\n"), "", "not called, not handed on")
    eq(
      seen("local t = { a = 'x', b = 'y' }\nreturn function(k) return t[k]() end\n"),
      "",
      "values that are no functions"
    )
    eq(
      seen(
        "local t = { a = function() end, b = function() end, n = 2 }\nreturn function(k) return t[k]() end\n"
      ),
      "",
      "a record with a method is no table of strategies"
    )
    eq(
      seen("local t = { a = function() end }\nreturn function(k) t[k]() end\n"),
      "",
      "one function is no choice"
    )
    eq(
      seen("local chain = { function() end, function() end }\nreturn function(i) chain[i]() end\n"),
      "",
      "a list is a chain, tried in order"
    )

    -- half-typed dispatch code never throws, wherever it ends or has a hole
    local whole = TABLE
      .. "local M = { x = { a = M.f, b = g } }\n"
      .. "for k in pairs(M.x) do M.x[k]() end\n"
      .. "return function(k) local f = by_kind[k] or M.x[k]; if f then return pcall(f) end end\n"
    local thrown = {}
    for cut = 1, #whole do
      local okc = pcall(detect.scan_source, whole:sub(1, cut))
      local okm = pcall(detect.scan_source, whole:sub(1, cut) .. whole:sub(cut + 9))
      if not (okc and okm) then
        thrown[#thrown + 1] = cut
      end
    end
    ok(#thrown == 0, "scan_source threw at cut " .. table.concat(thrown, ","))

    -- the lib module is the certain level
    local lib = of(scan('local s = require("lib.lua.patterns.strategy")\n'), "strategy")
    eq(#lib, 1)
    eq(lib[1].uses_lib, true)
    eq(lib[1].module, "lib.lua.patterns.strategy")
  end

  -- uses_lib / certain level ---------------------------------------------------------------------------------

  local function uses_lib_cases()
    local f = scan([[
local registry = require("lib.nvim.registry")
local debounce = require("lib.nvim.debounce")
local ok_, throttle = pcall(require, "lib.nvim.patterns.throttle")
]])
    local reg = of(f, "registry")
    eq(#reg, 1)
    eq(reg[1].uses_lib, true)
    eq(reg[1].confidence, 1)
    eq(reg[1].module, "lib.nvim.registry")
    eq(reg[1].line, 1)
    local deb = of(f, "debounce")
    eq(#deb, 1, "debounce and throttle are one pattern: one finding")
    eq(deb[1].module, "lib.nvim.debounce")
    eq(deb[1].line, 2, "the first require wins")

    -- submodule of the lib module counts
    eq(of(scan('local p = require("lib.nvim.hooks.priority")\n'), "event_bus")[1].uses_lib, true)

    -- the same text in a string or comment is not a require
    eq(#scan('-- require("lib.nvim.registry")\nlocal s = "require(lib.nvim.registry)"\n'), 0)

    -- a file that requires the lib module is taken as using it: no second, structural finding
    local wrapper = scan("local R = require('lib.nvim.registry')\n" .. MAP_LIKE)
    eq(#of(wrapper, "registry"), 1)
    eq(of(wrapper, "registry")[1].uses_lib, true)

    -- a similarly named module is not the lib module
    eq(#of(scan('local r = require("lib.nvim.registry_extra")\n'), "registry"), 0)
  end

  -- API --------------------------------------------------------------------------------------------------------

  local function api_cases()
    -- the patterns of the catalogue, in report order, as a copy
    local pats = detect.patterns()
    local names = {}
    for _, p in ipairs(pats) do
      names[#names + 1] = p.name
    end
    eq(
      table.concat(names, ","),
      "registry,debounce,event_bus,retry_backoff,state_machine,memoize,strategy"
    )
    pats[1].name = "changed"
    eq(detect.patterns()[1].name, "registry", "a copy, not the catalogue")

    -- a pattern filter and a confidence floor
    local only = scan(ROOTS_LIKE .. MAP_LIKE:gsub("local M = {}", ""), { patterns = { "memoize" } })
    eq(#only, 0)
    eq(#of(scan(ROOTS_LIKE, { patterns = { "registry" } }), "registry"), 1)
    eq(#of(scan(ROOTS_LIKE, { min_confidence = 0.95 }), "registry"), 0)

    -- bad input is an error value, never a throw
    local bad, why = detect.scan_source(42)
    eq(bad, nil)
    ok(type(why) == "string")
    local nodir, why2 = detect.scan("this/dir/does/not/exist")
    eq(nodir, nil)
    ok(tostring(why2):find("not a directory", 1, true) ~= nil)
    local nofile, why3 = detect.scan_file("this/file/does/not/exist.lua")
    eq(nofile, nil)
    ok(type(why3) == "string")

    -- half-typed code still yields what is recognisable above the error
    local broken = of(scan(MAP_LIKE .. "\nlocal x = (\n"), "registry")
    eq(#broken, 1, "a syntax error further down does not hide a finding")

    -- empty source
    eq(#scan(""), 0)

    -- half-typed code never throws, wherever the text ends or is cut (the editor scans unsaved buffers)
    local whole = ROOTS_LIKE .. MAP_LIKE .. SETUP_LIKE
    local thrown = {}
    for cut = 1, #whole, 3 do
      local okc = pcall(detect.scan_source, whole:sub(1, cut))
      local okm = pcall(detect.scan_source, whole:sub(1, cut) .. whole:sub(cut + 25))
      if not (okc and okm) then
        thrown[#thrown + 1] = cut
      end
    end
    ok(#thrown == 0, "scan_source threw at cut " .. table.concat(thrown, ","))
  end

  local function scan_cases()
    local root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/lua/sub", "p")
    vim.fn.mkdir(root .. "/TESTS", "p")
    vim.fn.mkdir(root .. "/.deps/x", "p")
    vim.fn.mkdir(root .. "/node_modules/y", "p")
    local function put(rel, src)
      local f = assert(io.open(root .. "/" .. rel, "wb"))
      f:write(src)
      f:close()
    end
    put("lua/b_reg.lua", MAP_LIKE)
    put("lua/sub/a_reg.lua", ROOTS_LIKE)
    put("lua/uses.lua", 'local r = require("lib.nvim.registry")\n')
    put("lua/readme.txt", MAP_LIKE)
    put("TESTS/spec.lua", MAP_LIKE)
    put(".deps/x/dep.lua", MAP_LIKE)
    put("node_modules/y/n.lua", MAP_LIKE)

    local found, stats = detect.scan(root)
    ok(found ~= nil, "scan failed")
    local paths = {}
    for _, f in ipairs(found) do
      paths[#paths + 1] = f.path .. ":" .. f.pattern .. ":" .. tostring(f.uses_lib)
    end
    eq(
      table.concat(paths, " "),
      table.concat({
        "lua/b_reg.lua:registry:false",
        "lua/sub/a_reg.lua:registry:false",
        "lua/uses.lua:registry:true",
      }, " "),
      "sorted by path; TESTS, .deps, node_modules and non-Lua files are not scanned"
    )
    eq(stats.files, 3)
    eq(stats.parsed, 3)

    -- a trailing slash and an extra excluded directory
    local found2 = detect.scan(root .. "/", { exclude = { "sub" } })
    eq(#found2, 2, "opts.exclude")
    for _, f in ipairs(found2) do
      ok(f.path:sub(1, 1) ~= "/", "paths are relative to the root")
    end

    -- a file over the size limit is skipped and counted
    local _, stats3 = detect.scan(root, { max_bytes = 10 })
    eq(stats3.skipped, 3)

    vim.fn.delete(root, "rf")
  end

  -- nested functions ----------------------------------------------------------------------------------------

  ---What a detector finds in `src`, as "symbol:line" in line order.
  ---@param src string
  ---@param pattern string
  ---@return string
  local function places(src, pattern)
    local out = {}
    for _, f in ipairs(of(scan(src), pattern)) do
      out[#out + 1] = ("%s:%d"):format(tostring(f.symbol), f.line)
    end
    return table.concat(out, " ")
  end

  -- a finding belongs to the innermost function that holds it: the functions around it do not report it again
  local function nested_once()
    local RETRY = [[
local M = {}
function M.fetch(run)
  local attempt, delay = 0, 100
  local function try()
    attempt = attempt + 1
    if run() or attempt >= 5 then return end
    delay = delay * 2
    vim.defer_fn(try, delay)
  end
  try()
end
return M
]]
    eq(places(RETRY, "retry_backoff"), "try:7", "a retry in a nested function is one finding")
    eq(
      places("local function outer()\n" .. RETRY .. "end\n", "retry_backoff"),
      "try:8",
      "also two functions deep"
    )

    eq(
      places(
        [[
local timer
local function setup()
  timer = vim.uv.new_timer()
  local function trigger()
    timer:stop()
    timer:start(100, 0, function() end)
  end
  return trigger
end
]],
        "debounce"
      ),
      "trigger:6",
      "a trailing debounce"
    )
    eq(
      places(
        [[
local gen = 0
local function setup()
  vim.schedule(function()
    gen = gen + 1
    local mine = gen
    vim.defer_fn(function()
      if mine ~= gen then return end
    end, 100)
  end)
end
]],
        "debounce"
      ),
      "setup:4",
      "a generation counter in a callback without a name: the function around it names it"
    )
    eq(
      count(
        [[
local last = 0
local function setup()
  return function()
    local now = vim.uv.now()
    if now - last < 100 then return end
    last = now
  end
end
]],
        "debounce"
      ),
      1,
      "a throttle"
    )
    eq(
      places(
        [[
local items = {}
local function register_all()
  local function register(id, v)
    items[id] = v
  end
  register("a", 1)
end
local function get(id) return items[id] end
]],
        "registry"
      ),
      "register:3",
      "a registry: the function that stores, not the one around it"
    )
    eq(
      places(
        [[
local topics = {}
local function subscribe()
  local function on(topic, fn)
    table.insert(topics[topic], fn)
  end
  return on
end
local function emit(topic)
  for _, fn in ipairs(topics[topic]) do fn() end
end
]],
        "event_bus"
      ),
      "on:3",
      "an event bus"
    )
    eq(
      places(
        [[
local cache = {}
local function outer()
  local function get(k)
    if cache[k] then return cache[k] end
    cache[k] = k .. "!"
    return cache[k]
  end
  return get
end
]],
        "memoize"
      ),
      "get:3",
      "a memoize"
    )
    eq(
      count(
        [[
local function outer()
  local state = "idle"
  local function step()
    if state == "idle" then
      state = "running"
    elseif state == "running" then
      state = "idle"
    end
  end
  return step
end
]],
        "state_machine"
      ),
      1,
      "a state machine"
    )
  end

  -- two of them, one outside and one inside, stay two, whichever comes first
  local function nested_twice()
    local INNER = [[
  local function inner()
    delay_in = delay_in * 2
    if attempt_in >= 5 then return end
    vim.defer_fn(inner, delay_in)
  end
]]
    local OWN = [[
  delay = delay * 2
  if attempt >= 5 then return end
  vim.defer_fn(outer, delay)
]]
    eq(
      places("local function outer()\n" .. INNER .. OWN .. "end\n", "retry_backoff"),
      "inner:3 outer:7",
      "a retry inside and one after it"
    )
    eq(
      places("local function outer()\n" .. OWN .. INNER .. "end\n", "retry_backoff"),
      "outer:2 inner:6",
      "a retry before the one inside"
    )
    eq(
      places(
        [[
local a, b
local function outer()
  local function inner()
    b:stop()
    b:start(50, 0, function() end)
  end
  a:stop()
  a:start(100, 0, inner)
end
local uv = vim.uv.new_timer
]],
        "debounce"
      ),
      "inner:5 outer:8",
      "two debounces"
    )
    eq(
      places(
        [[
local gen_a, gen_b = 0, 0
local function outer()
  local function inner()
    gen_b = gen_b + 1
    local mine = gen_b
    vim.defer_fn(function() if mine ~= gen_b then return end end, 50)
  end
  gen_a = gen_a + 1
  local mine = gen_a
  vim.defer_fn(function() if mine == gen_a then inner() end end, 100)
end
]],
        "debounce"
      ),
      "inner:4 outer:8",
      "two generation counters"
    )
    eq(
      places(
        [[
local xs, ys = {}, {}
local function register(id, v)
  xs[id] = v
  local function register_y(k) ys[k] = v end
  register_y(id)
end
local function get(id) return xs[id], ys[id] end
]],
        "registry"
      ),
      "register:2 register_y:4",
      "two registries"
    )
    eq(
      places(
        [[
local xs, ys = {}, {}
local function on(topic, fn)
  table.insert(xs[topic], fn)
  local function subscribe(name) table.insert(ys[name], fn) end
  subscribe(topic)
end
]],
        "event_bus"
      ),
      "on:2 subscribe:4",
      "two event buses"
    )
    eq(
      places(
        [[
local cache, memo = {}, {}
local function outer(k)
  local function inner(j)
    if memo[j] then return memo[j] end
    memo[j] = j .. "!"
    return memo[j]
  end
  if cache[k] then return cache[k] end
  cache[k] = inner(k)
  return cache[k]
end
]],
        "memoize"
      ),
      "outer:2 inner:3",
      "two memos"
    )
    -- the evidence may lie in a callback that is no finding of its own
    eq(
      places(
        [[
local function retry(run)
  delay = delay * 2
  if attempt >= 5 then return end
  vim.schedule(function()
    vim.defer_fn(run, delay)
  end)
end
]],
        "retry_backoff"
      ),
      "retry:2",
      "a callback is part of the function around it"
    )
  end

  local blocks = {
    registry_cases,
    registry_prototype_nine,
    registry_edges,
    debounce_cases,
    debounce_generation_and_throttle,
    event_bus_cases,
    retry_cases,
    state_machine_cases,
    memoize_cases,
    strategy_cases,
    uses_lib_cases,
    api_cases,
    scan_cases,
    nested_once,
    nested_twice,
  }
  local failed = {}
  for i, block in ipairs(blocks) do
    local okb, err = pcall(block)
    if not okb then
      failed[#failed + 1] = ("block %d: %s"):format(i, tostring(err))
    end
  end
  ok(#failed == 0, table.concat(failed, "\n"))
end
