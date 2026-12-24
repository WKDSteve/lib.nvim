-- TESTS/cross_reveal_policy_spec.lua -- cross.reveal_in_fm hands win_reveal.ps1 to PowerShell as text: a script file is
-- refused where the execution policy allows no unsigned script. No window is opened: the spawn is replaced, and the one
-- real run is handed a path that the script refuses before it starts Explorer.

return function(H)
  local eq, ok = H.eq, H.ok
  local reveal = require("lib.nvim.cross.reveal_in_fm")
  local file = vim.fn.tempname() .. " it's.txt"
  vim.fn.writefile({ "x" }, file)

  ---What `reveal(target)` starts as on `os_name` ("windows"|"wsl").
  ---@return string[]
  local function started(os_name, target, opts)
    local ran
    local function platform(name)
      return function()
        return name == os_name
      end
    end
    local loaded = package.loaded
    H.with_patched(loaded, "lib.nvim.cross.platform.is_windows", platform("windows"), function()
      H.with_patched(loaded, "lib.nvim.cross.platform.is_wsl", platform("wsl"), function()
        H.with_patched(vim.fn, "executable", function()
          return 1
        end, function()
          H.with_patched(require("lib.nvim.cross.fs.wslpath"), "to_win", function(path)
            return "W:" .. path:gsub("/", "\\")
          end, function()
            H.with_patched(vim, "system", function(argv)
              ran = argv
              return {}
            end, function()
              ok(reveal(target, opts), os_name .. ": " .. target)
            end)
          end)
        end)
      end)
    end)
    return ran
  end

  for os_name, exe in pairs({ windows = "powershell", wsl = "powershell.exe" }) do
    local argv = started(os_name, file, { reuse = true })
    eq(argv[1], exe, os_name .. ": the program")
    eq(
      table.concat(argv, " ", 2, 4),
      "-NoProfile -NonInteractive -Command",
      os_name .. ": no policy switch, no script file"
    )
    eq(#argv, 5, os_name .. ": the text is one argument")
    ok(argv[5]:find("AttachThreadInput", 1, true) ~= nil, os_name .. ": the text is the script")
    ok(vim.endswith(argv[5], " it''s.txt' -Select -Reuse"), os_name .. ": path and switches")
    ok(#argv[5] < 16000, os_name .. ": far from the end of a command line")
  end
  local folder = started("windows", vim.fs.dirname(file))
  ok(not folder[5]:find("-Select$") and vim.endswith(folder[5], "'"), "a folder is not selected")

  if vim.fn.has("win32") == 1 and vim.fn.executable("powershell") == 1 then
    local argv = started("windows", 'C:\\no"such')
    local res = vim
      .system(argv, { text = true, timeout = 90000, env = { PSExecutionPolicyPreference = "Restricted" } })
      :wait()
    eq(res.code, 1, "Restricted: the script ends itself")
    ok(
      (res.stderr or ""):find('refusing a path containing a double quote: C:\\no"such', 1, true)
        ~= nil,
      "Restricted: the script ran: " .. tostring(res.stderr)
    )
  end
  vim.fn.delete(file)
end
