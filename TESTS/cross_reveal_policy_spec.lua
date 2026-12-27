-- TESTS/cross_reveal_policy_spec.lua -- cross.reveal_in_fm runs win_reveal.ps1 with -File and no policy switch; where
-- the execution policy refuses it, it warns and opens the window without the helper. No window is opened: every spawn is
-- replaced, and the real runs are handed a path that the script refuses before it starts Explorer.

return function(H)
  local eq, ok = H.eq, H.ok
  local reveal = require("lib.nvim.cross.reveal_in_fm")
  local file = vim.fn.tempname() .. " it's.txt"
  vim.fn.writefile({ "x" }, file)

  local explorer = require("lib.nvim.cross.reveal_in_fm.explorer")
  local run = require("lib.nvim.cross.run")
  local notify = require("lib.nvim.notify")

  ---`reveal(target)` on `os_name` ("windows"|"wsl"), the helper ending with `result`.
  ---@return string[] argv, table seen  What was started, what happened after it.
  local function started(os_name, target, opts, result, missing)
    local argv
    local seen = { bare = {}, warned = {} }
    local function platform(name)
      return function()
        return name == os_name
      end
    end
    local function bare(path)
      seen.bare[#seen.bare + 1] = path
      return true
    end
    local loaded = package.loaded
    H.with_patched(loaded, "lib.nvim.cross.platform.is_windows", platform("windows"), function()
      H.with_patched(loaded, "lib.nvim.cross.platform.is_wsl", platform("wsl"), function()
        local executable = require("lib.nvim.cross.executable")
        local real = executable.on_search_path
        H.with_patched(executable, "on_search_path", function(name)
          if missing and missing[name] then
            return nil
          end
          return real(name) or ("C:\\tools\\" .. name .. ".exe")
        end, function()
          H.with_patched(vim.fn, "executable", function(name)
            return (missing and missing[name]) and 0 or 1
          end, function()
            H.with_patched(require("lib.nvim.cross.fs.wslpath"), "to_win", function(path)
              return "W:" .. path:gsub("/", "\\")
            end, function()
              H.with_patched(vim, "system", function(cmd, _, on_exit)
                argv = cmd
                if on_exit and result then
                  on_exit(result)
                end
                return {}
              end, function()
                H.with_patched(explorer, "select", bare, function()
                  H.with_patched(run, "run_detached", function(cmd)
                    return bare(cmd)
                  end, function()
                    H.with_patched(notify, "create", function()
                      return {
                        warn = function(text)
                          seen.warned[#seen.warned + 1] = text
                        end,
                      }
                    end, function()
                      ok(reveal(target, opts), os_name .. ": " .. target)
                      vim.wait(200, function()
                        return #seen.bare > 0
                      end, 10)
                    end)
                  end)
                end)
              end)
            end)
          end)
        end)
      end)
    end)
    return argv, seen
  end

  -- 5.1 wraps its text; the decision does not depend on the text at all
  local refusal =
    { code = 1, stdout = "", stderr = "FullyQualifiedErrorId : Unauthoriz\r\nedAccess" }
  for os_name, exe in pairs({ windows = "pwsh", wsl = "pwsh.exe" }) do
    local argv, seen = started(os_name, file, { reuse = true }, { code = 0, stderr = "" })
    eq(
      argv[1]:match("[^\\]+$"),
      os_name == "windows" and exe .. ".exe" or exe,
      os_name .. ": the program"
    )
    eq(
      table.concat(argv, " ", 2, 4),
      "-NoProfile -NonInteractive -File",
      os_name .. ": no policy switch"
    )
    ok(argv[5]:find("win_reveal.ps1", 1, true), os_name .. ": the script file")
    eq(argv[#argv - 1] .. argv[#argv], "-Select-Reuse", os_name .. ": the switches")
    eq(#seen.bare + #seen.warned, 0, os_name .. ": a run that works says nothing")

    local _, refused = started(os_name, file, nil, refusal)
    eq(#refused.warned, 1, os_name .. ": a refusal is said")
    eq(#refused.bare, 1, os_name .. ": and the window opens without the helper")

    local _, unknown =
      started(os_name, file, nil, { code = 1, stdout = "", stderr = "something else" })
    eq(
      #unknown.bare,
      1,
      os_name .. ": a script that never ran opens the window, whatever the reason"
    )
    local ran = { code = 1, stdout = "LIB_PS_STARTED\r\n", stderr = "no window found" }
    local _, broke = started(os_name, file, nil, ran)
    eq(#broke.bare + #broke.warned, 0, os_name .. ": a failure of the script itself is left alone")
  end

  -- the order of cross.fs.lock: pwsh first, Windows PowerShell where there is no pwsh
  local old = started("windows", file, nil, nil, { pwsh = true })
  eq(old[1]:match("[^\\]+$"), "powershell.exe", "windows without pwsh")
  old = started("wsl", file, nil, nil, { ["pwsh.exe"] = true })
  eq(old[1], "powershell.exe", "wsl without pwsh")

  if vim.fn.has("win32") == 1 and vim.fn.executable("powershell") == 1 then
    local argv = started("windows", 'C:\\no"such', nil, nil, { pwsh = true })
    local function under(policy)
      return vim
        .system(argv, {
          text = true,
          timeout = 90000,
          env = require("lib.nvim.cross.run.env").spelled(
            { PSExecutionPolicyPreference = policy },
            vim.uv.os_environ()
          ),
        })
        :wait()
    end
    local ran = under("RemoteSigned")
    ok(
      (ran.stderr or ""):find('refusing a path containing a double quote: C:\\no"such', 1, true),
      "RemoteSigned: the script ran: " .. tostring(ran.stderr)
    )
    local mark = require("lib.nvim.cross.powershell").started
    ok(mark(ran.stdout), "RemoteSigned: the start marker")
    ok(not mark(under("Restricted").stdout), "Restricted: no start marker")
    ok(
      require("lib.nvim.cross.powershell").is_policy_refusal(under("Restricted").stderr),
      "Restricted: the refusal is recognized"
    )
  end
  vim.fn.delete(file)
end
