-- TESTS/cross_run_shell_args_spec.lua — the exact argument list of lib.nvim.cross.run
-- Starts no process: both platforms are asked for through a stubbed `lib` facade.

return function(H)
  local eq = H.eq

  local run = require("lib.nvim.cross.run")

  local saved = package.loaded["lib"]
  local function as_platform(windows, body)
    package.loaded["lib"] = {
      is_windows = function()
        return windows
      end,
      is_wsl = function()
        return false
      end,
    }
    local ran, err = pcall(body)
    package.loaded["lib"] = saved
    assert(ran, err)
  end

  as_platform(true, function()
    eq(
      (table.concat(run.argv("echo x"), "|"):gsub("^.*[\\/]", ""):gsub("%.exe|", "|", 1)),
      "powershell|-NoProfile|-Command|echo x",
      "argv: PowerShell is started without an execution policy switch"
    )
  end)

  as_platform(false, function()
    eq(table.concat(run.argv("echo x"), "|"), "sh|-lc|echo x", "argv: POSIX shell")
  end)
end
