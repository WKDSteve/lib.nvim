-- TESTS/aggregator_parity_spec.lua — the three strategies offer the same names
--
-- The name sets come from `lib.strategies.control`, so a key added to one strategy only is
-- caught without touching this spec. Two passes:
--
--   1. with the real modules: every name of every strategy resolves, with the calls that
--      open a window, start a process or write outside the temp directory made to raise;
--   2. with stand-ins: every `lib.*` module a strategy asks for is replaced by a double
--      that only knows its own dotted path. A function returns that path when called, a
--      table answers it under a private key. The proxies and wrappers of "lazy" can so be
--      told apart from a neighbour, which plain identity cannot do.

local STRATEGIES = { "eager", "lazy", "metatable" }
local PATH_KEY = "__parity_path"

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop

  local control = require("lib.strategies.control")
  require("lib")
  local registered = control.active()

  local cached = {}
  for _, name in ipairs(STRATEGIES) do
    cached[name] = package.loaded["lib.strategies." .. name]
  end

  -- A fresh load registers the strategy, so `control.keys` answers for this one.
  local function load_strategies()
    local out = {}
    for _, name in ipairs(STRATEGIES) do
      package.loaded["lib.strategies." .. name] = nil
      local aggregate = require("lib.strategies." .. name)
      local set = {}
      for _, key in ipairs(control.keys(aggregate)) do
        set[key] = true
      end
      out[name] = { aggregate = aggregate, keys = set }
    end
    return out
  end

  local patched = {}
  local function patch(target, key, value)
    patched[#patched + 1] = { target, key, rawget(target, key) }
    rawset(target, key, value)
  end
  local function restore()
    for i = #patched, 1, -1 do
      local p = patched[i]
      rawset(p[1], p[2], p[3])
    end
    patched = {}
  end

  local function trap_side_effects()
    local function forbid(target, key)
      patch(target, key, function()
        error("aggregator parity: loading a name called " .. key, 2)
      end)
    end
    forbid(vim.api, "nvim_open_win")
    forbid(vim.api, "nvim_open_term")
    forbid(vim, "system")
    forbid(vim.fn, "jobstart")
    forbid(vim.fn, "system")
    forbid(vim.fn, "systemlist")
    forbid(uv, "spawn")

    local temp = vim.fs.normalize(vim.fs.dirname(vim.fn.tempname())):lower()
    local function guard(target, key, writes)
      local real = target[key]
      patch(target, key, function(path, ...)
        if writes(...) and not vim.fs.normalize(tostring(path)):lower():find(temp, 1, true) then
          error(("aggregator parity: loading a name wrote %s (%s)"):format(tostring(path), key), 2)
        end
        return real(path, ...)
      end)
    end
    local function always()
      return true
    end
    local function write_mode(mode)
      return mode ~= nil and tostring(mode):find("[wa+]") ~= nil
    end
    guard(io, "open", write_mode)
    guard(uv, "fs_open", write_mode)
    guard(uv, "fs_mkdir", always)
    guard(vim.fn, "mkdir", always)
  end

  local function check()
    -- ── pass 1: real modules ──────────────────────────────────────────────────
    trap_side_effects()
    local real = load_strategies()

    local all = {}
    for _, name in ipairs(STRATEGIES) do
      for key in pairs(real[name].keys) do
        all[key] = true
      end
    end
    local names = vim.tbl_keys(all)
    table.sort(names)
    -- An enumeration that finds nothing would pass everything below.
    ok(#names > 50, "aggregator parity: the key sets were enumerated")

    local missing = {}
    for _, name in ipairs(STRATEGIES) do
      for _, key in ipairs(names) do
        if not real[name].keys[key] then
          missing[#missing + 1] = name .. " lacks " .. key
        end
      end
    end
    eq(table.concat(missing, ", "), "", "aggregator parity: the same names everywhere")

    for _, name in ipairs(STRATEGIES) do
      for _, key in ipairs(names) do
        local read_ok, value = pcall(function()
          local v = real[name].aggregate[key]
          -- A proxy loads its module on the first read of a field.
          if type(v) == "table" then
            local index_ok, index_err = pcall(function()
              return v[PATH_KEY]
            end)
            -- The proxy of a function module cannot be indexed, but has loaded it by then.
            if not index_ok and not tostring(index_err):find("attempt to index", 1, true) then
              error(index_err, 0)
            end
          end
          return v
        end)
        ok(read_ok and value ~= nil, name .. ": lib." .. key .. " loads: " .. tostring(value))
      end
    end
    restore()

    -- ── pass 2: stand-ins ─────────────────────────────────────────────────────
    local real_require = require
    local doubles = {}
    local function double(value, path)
      local kind = type(value)
      if kind ~= "function" and kind ~= "table" then
        return value
      end
      if doubles[value] then
        return doubles[value]
      end
      local stand_in
      if kind == "function" then
        stand_in = function()
          return path
        end
      else
        local mt = {
          __index = function(_, key)
            if key == PATH_KEY then
              return path
            end
            return double(value[key], path .. "." .. tostring(key))
          end,
        }
        local real_mt = getmetatable(value)
        if real_mt and real_mt.__call then
          mt.__call = function()
            return path
          end
        end
        stand_in = setmetatable({}, mt)
      end
      doubles[value] = stand_in
      return stand_in
    end

    local fake_require
    fake_require = function(module)
      if not module:find("^lib%.") or module:find("^lib%.strategies%.") then
        return real_require(module)
      end
      -- A module body that still has to run must see the real `require`.
      rawset(_G, "require", real_require)
      local loaded_ok, value = pcall(real_require, module)
      rawset(_G, "require", fake_require)
      if not loaded_ok then
        error(value, 0)
      end
      return double(value, module)
    end
    patch(_G, "require", fake_require)

    local fake = load_strategies()
    for _, key in ipairs(names) do
      local want = fake.eager.aggregate[key]
      for _, name in ipairs({ "lazy", "metatable" }) do
        local label = ("aggregator parity: %s lib.%s is eager's"):format(name, key)
        local got = fake[name].aggregate[key]
        if type(want) == "function" then
          local call_ok, path = pcall(got)
          ok(call_ok, label .. ", callable: " .. tostring(path))
          eq(path, want(), label)
        else
          eq(type(got), "table", label .. " (type)")
          eq(got[PATH_KEY], want[PATH_KEY], label)
          local mt = getmetatable(want)
          if mt and mt.__call then
            local call_ok, path = pcall(got)
            ok(call_ok, label .. ", callable: " .. tostring(path))
            eq(path, want(), label .. " (call)")
          end
        end
      end
    end
  end

  local run_ok, err = pcall(check)
  restore()
  for _, name in ipairs(STRATEGIES) do
    package.loaded["lib.strategies." .. name] = cached[name]
  end
  -- Loading a strategy registers it; hand the introspection hook back to the active one.
  if registered then
    control.register(registered)
  end

  if not run_ok then
    error(err, 0)
  end
end
