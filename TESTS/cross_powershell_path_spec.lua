-- TESTS/cross_powershell_path_spec.lua -- on Windows every start of PowerShell names its full path: for a bare name
-- the current directory (the opened project) would come first. Nothing is started and no program is faked on disk.

return function(H)
  local eq = H.eq
  local executable = require("lib.nvim.cross.executable")
  local uv = vim.uv or vim.loop

  local function on_windows(found, fn)
    H.with_patched(executable, "on_search_path", function(name)
      return found[name] and ([[C:\tools\]] .. name .. ".exe") or nil
    end, function()
      H.with_patched(package.loaded, "lib.nvim.cross.platform.is_windows", function()
        return true
      end, function()
        H.with_patched(package.loaded, "lib.nvim.cross.platform.is_wsl", function()
          return false
        end, fn)
      end)
    end)
  end

  local both = { powershell = true, pwsh = true }

  on_windows(both, function()
    eq(executable.powershell("powershell"), [[C:\tools\powershell.exe]], "the name")
    eq(executable.powershell("powershell.exe"), [[C:\tools\powershell.exe]], "with .exe")
    eq(executable.powershell("pwsh"), [[C:\tools\pwsh.exe]], "pwsh")
  end)
  on_windows({}, function()
    local path = executable.powershell("pwsh")
    H.ok(
      path:find([[^%a:\.*\WindowsPowerShell\v1%.0\powershell%.exe$]]),
      "not on PATH: Windows PowerShell by its full path, never a bare name: " .. path
    )
  end)

  on_windows(both, function()
    local run = require("lib.nvim.cross.run")
    eq(run.argv("echo x")[1], [[C:\tools\powershell.exe]], "cross.run")

    local info = require("lib.nvim.system.info")
    H.with_patched(vim.fn, "executable", function()
      return 1
    end, function()
      eq(info.build_cmd({ prefer_fetch = false })[1], [[C:\tools\pwsh.exe]], "system.info")
    end)

    local cmd
    require("lib.nvim.clipboard_image").save(vim.fn.tempname() .. ".png", {
      platform = "windows",
      system = function(argv)
        cmd = argv
        return { code = 1, stderr = "" }
      end,
    })
    eq(cmd[1], [[C:\tools\powershell.exe]], "clipboard_image")

    local png = vim.fn.tempname() .. ".png"
    local fd = assert(uv.fs_open(png, "w", 420))
    uv.fs_write(fd, "\137PNG\r\n\26\nx")
    uv.fs_close(fd)
    for module, start in pairs({
      ["lib.nvim.cross.copy_html_to_clipboard"] = function(clip)
        clip.copy("<b>x</b>", "x")
      end,
      ["lib.nvim.cross.copy_image_to_clipboard"] = function(clip)
        clip.copy(png)
      end,
    }) do
      local clip = require(module)
      local argv
      H.with_patched(clip, "detect", function()
        return {
          windows = true,
          has = function()
            return true
          end,
        }
      end, function()
        H.with_patched(vim, "system", function(spawned)
          argv = spawned
          return {}
        end, function()
          start(clip)
        end)
      end)
      eq(argv[1], [[C:\tools\powershell.exe]], module)
    end
    vim.fn.delete(png)
  end)

  -- elsewhere (WSL included) the name stays: nothing looks into the current directory there
  H.with_patched(package.loaded, "lib.nvim.cross.platform.is_windows", function()
    return false
  end, function()
    eq(executable.powershell("powershell.exe"), "powershell.exe", "not Windows")
  end)

  -- cross.run.shell() is called from libuv callbacks, where vim.fn and vim.env raise E5560
  local done, ran, why
  -- cold platform detection, as in a fresh process
  local saved_wsl = package.loaded["lib.nvim.cross.platform.is_wsl"]
  package.loaded["lib.nvim.cross.platform.is_wsl"] = nil
  local timer = assert(uv.new_timer())
  timer:start(1, 0, function()
    ran, why = pcall(function()
      require("lib.nvim.cross.platform.is_wsl")()
      return require("lib.nvim.cross.run").argv("x")
    end)
    done = true
    timer:close()
  end)
  vim.wait(3000, function()
    return done
  end)
  package.loaded["lib.nvim.cross.platform.is_wsl"] = saved_wsl
  H.ok(done and ran, "run.argv in a fast event: " .. tostring(why))
end
