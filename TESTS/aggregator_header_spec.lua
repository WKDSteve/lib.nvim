-- TESTS/aggregator_header_spec.lua — every name the header of lib/init.lua shows
--
-- The header of `lua/lib/init.lua` is the first thing a consumer reads; `lib.tables` stood
-- there while no strategy knew the key. The names are parsed out of that header, so a name
-- added there is covered without touching this spec. Each one is read once per strategy
-- ("all strategies expose the same surface"), with the ways to open a window or start a
-- process made to raise.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop

  local path = vim.api.nvim_get_runtime_file("lua/lib/init.lua", false)[1]
  ok(path ~= nil, "aggregator header: lua/lib/init.lua is on the runtimepath")

  -- The usage lines of the leading comment block: `---   lib.<name>   -- -> <module>`.
  local names = {}
  for _, line in ipairs(H.read_lines(path)) do
    if not line:match("^%-%-%-") then
      break
    end
    local name, rest = line:match("^%-%-%-%s+lib%.([%a_][%w_]*)(.*)$")
    if name then
      local target = rest:match("^%s*%-%-%s*%->%s*([%w_%.]+)%s*$")
      ok(target ~= nil, "aggregator header: `lib." .. name .. "` names its module")
      names[#names + 1] = { name = name, target = target }
    end
  end
  -- A parser that finds nothing would pass everything below.
  ok(#names >= 2, "aggregator header: the usage lines were found")

  local control = require("lib.strategies.control")
  require("lib")
  local registered = control.active()

  local traps = {
    { vim.api, "nvim_open_win" },
    { vim.api, "nvim_open_term" },
    { vim, "system" },
    { vim.fn, "jobstart" },
    { vim.fn, "system" },
    { vim.fn, "systemlist" },
    { uv, "spawn" },
  }
  local real = {}
  for i, trap in ipairs(traps) do
    real[i] = rawget(trap[1], trap[2])
    rawset(trap[1], trap[2], function()
      error("aggregator header: loading a name called " .. trap[2], 2)
    end)
  end

  local run_ok, err = pcall(function()
    for _, strategy in ipairs({ "metatable", "lazy", "eager" }) do
      local aggregate = require("lib.strategies." .. strategy)
      for _, entry in ipairs(names) do
        local label = strategy .. ": lib." .. entry.name
        local read_ok, value = pcall(function()
          return aggregate[entry.name]
        end)
        ok(read_ok and value ~= nil, label .. " resolves: " .. tostring(value))
        local module = require(entry.target)
        -- "lazy" hands out a proxy, so compare what it serves, not the table itself.
        if strategy == "lazy" then
          local key = next(module)
          ok(key ~= nil, label .. ": the module has something to compare")
          eq(value[key], module[key], label .. " serves " .. entry.target)
        else
          eq(value, module, label .. " is " .. entry.target)
        end
      end
    end
  end)

  for i, trap in ipairs(traps) do
    rawset(trap[1], trap[2], real[i])
  end
  -- Loading a strategy registers it; hand the introspection hook back to the active one.
  if registered then
    control.register(registered)
  end

  if not run_ok then
    error(err, 0)
  end
end
