-- TESTS/deps_health_python_spec.lua — lib.nvim.deps.health, `python_module` entries: the interpreter must be
-- one Vim can start. On Windows the PATH index also lists the Store's `python3.exe` alias, which
-- `vim.fn.system` refuses with E475, so :checkhealth raised.

return function(H)
  local eq, ok = H.eq, H.ok

  local core = require("lib.nvim.core")
  local health = require("lib.nvim.deps.health")

  local has_exec, first_available = core.has_exec, core.first_available
  local executable, system = vim.fn.executable, vim.fn.system
  local used, startable = {}, { python = true }

  -- What the index says: both names are there. What Vim says: only `startable` ones can be started.
  core.has_exec = function(name)
    return name == "python3" or name == "python"
  end
  core.first_available = function()
    return "python3"
  end
  vim.fn.executable = function(name)
    return startable[name] and 1 or 0
  end
  vim.fn.system = function(argv)
    local name = H.program_name(argv[1])
    if not startable[name] then
      error("Vim:E475: Invalid value for argument cmd: '" .. argv[1] .. "' is not executable")
    end
    used[#used + 1] = name
    return ""
  end

  local first_ok, first_err = pcall(health.report, { { python_module = "some_module" } })
  startable = {}
  local none_ok, none_err = pcall(health.report, { { python_module = "some_module" } })

  core.has_exec, core.first_available = has_exec, first_available
  vim.fn.executable, vim.fn.system = executable, system

  ok(first_ok, "report() with an alias first on PATH: " .. tostring(first_err))
  eq(table.concat(used, ","), "python", "the interpreter Vim can start is asked")
  ok(none_ok, "report() with no startable interpreter: " .. tostring(none_err))
end
