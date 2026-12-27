---@diagnostic disable: need-check-nil, duplicate-set-field, missing-fields
-- TESTS/planted_sites_spec.lua -- the modules of lib.nvim that start a program take the one of $PATH, never a file of
-- the current folder (Windows looks there first). Nothing is started: vim.system, jobstart, systemlist and uv.spawn
-- only record what they are given, and every file is empty.

return function(H)
  local eq, ok = H.eq, H.ok

  if vim.fn.has("win32") == 0 then
    H.skipped(
      "the starting modules and the planted files",
      "only Windows looks into the current folder"
    )
    return
  end

  local uv = vim.uv or vim.loop
  local executable = require("lib.nvim.cross.executable")
  local root = vim.fn.tempname()
  local project, bin = root .. "\\project", root .. "\\bin"
  -- what a cloned repository brings along, and what is installed
  local planted = {
    "git.exe",
    "curl.exe",
    "powershell.exe",
    "pwsh.bat",
    "explorer.exe",
    "fd.exe",
    "wt.exe",
    "python.exe",
  }
  local installed = { "git.exe", "curl.exe", "powershell.exe", "python.exe" }
  for dir, names in pairs({ [project] = planted, [bin] = installed }) do
    vim.fn.mkdir(dir, "p")
    for _, name in ipairs(names) do
      vim.fn.writefile({}, dir .. "\\" .. name)
    end
  end

  local saved = {
    cwd = uv.cwd(),
    shell = vim.o.shell,
    path = uv.os_getenv("PATH"),
    pathext = uv.os_getenv("PATHEXT"),
    no_cwd = uv.os_getenv("NoDefaultCurrentDirectoryInExePath"),
    system = vim.system,
    jobstart = vim.fn.jobstart,
    systemlist = vim.fn.systemlist,
    spawn = uv.spawn,
  }
  local function setenv(name, value)
    vim.fn.setenv(name, value == nil and vim.NIL or value)
  end

  ---@type string[]  the program of every start
  local seen = {}

  local ran, problem = pcall(function()
    vim.o.shell = "cmd.exe"
    setenv("NoDefaultCurrentDirectoryInExePath", nil)
    setenv("PATHEXT", ".COM;.EXE;.BAT;.CMD")
    setenv("PATH", bin)
    uv.chdir(project)
    executable.clear()

    local job = {
      pid = 0,
      wait = function()
        return { code = 1, signal = 0, stdout = "", stderr = "" }
      end,
      is_closing = function()
        return true
      end,
      kill = function() end,
      write = function() end,
    }
    vim.system = function(cmd)
      seen[#seen + 1] = cmd[1]
      return job
    end
    vim.fn.jobstart = function(cmd)
      seen[#seen + 1] = cmd[1]
      return -1
    end
    vim.fn.systemlist = function(cmd)
      seen[#seen + 1] = cmd[1]
      return {}
    end
    uv.spawn = function(file)
      seen[#seen + 1] = file
      return nil, "ENOENT: no such file or directory"
    end

    ---`start` starts the file `want` of the bin folder, or with `want` nil a path that cannot exist.
    ---@param label string
    ---@param want string|nil
    ---@param start fun()
    local function starts(label, want, start)
      seen = {}
      start()
      ok(#seen >= 1, label .. ": something is started")
      local got = seen[1]:gsub("/", "\\")
      if want then
        eq(got:lower(), (bin .. "\\" .. want):gsub("/", "\\"):lower(), label)
      else
        ok(got:find("<not on PATH>", 1, true), label .. ": nothing to be started, got " .. got)
      end
    end

    starts("clipboard writer", "git.exe", function()
      require("lib.nvim.cross.copy_to_clipboard.writer").submit("x", { { "git" } }, function() end)
    end)

    starts("clipboard_image.save", "powershell.exe", function()
      require("lib.nvim.clipboard_image").save(root .. "\\image.png")
    end)

    starts("curl", "curl.exe", function()
      pcall(require("lib.nvim.net.curl").fetch_raw_blocking, "https://example.invalid/")
    end)

    starts("mcp client", "git.exe", function()
      local client = require("lib.nvim.mcp").client({ cmd = { "git" } })
      pcall(client.list_tools, client, function() end)
    end)

    starts("deps probe", "git.exe", function()
      require("lib.nvim.deps.detect").probe_ok({ probe = { "git", "planted-sites-spec" } })
    end)

    starts("fs.helper version", "git.exe", function()
      local role = uv.os_getenv("NVIM_MACHINE_ROLE")
      setenv("NVIM_MACHINE_ROLE", "default")
      require("lib.nvim.fs.helper").version_of("git")
      setenv("NVIM_MACHINE_ROLE", role)
    end)

    -- pwsh is only in the folder: the Windows PowerShell of PATH is taken, not the planted pwsh.bat
    local target = project .. "\\git.exe"
    starts("lock holders", "powershell.exe", function()
      require("lib.nvim.cross.fs.lock").who(target, function() end)
    end)
    starts("system.info", "powershell.exe", function()
      require("lib.nvim.system.info").get({ prefer_fetch = false })
    end)
    starts("reveal_in_fm", "powershell.exe", function()
      require("lib.nvim.cross.reveal_in_fm")(target)
    end)
    starts("powershell_profile", "powershell.exe", function()
      require("lib.nvim_usrcmds.actions").powershell_profile()
    end)

    -- only in the folder: nothing is started in its place
    starts("open_default.windows.start", nil, function()
      require("lib.nvim.cross.open_default.windows").start({ "explorer.exe", "C:\\" })
    end)

    -- (the app execution aliases of this user count as well: none here)
    local apps = uv.os_getenv("LOCALAPPDATA")
    setenv("LOCALAPPDATA", root)
    local runnable = require("lib.nvim.companion").is_runnable("wt.exe", true)
    setenv("LOCALAPPDATA", apps)
    eq(runnable, false, "companion: the wt.exe of the folder does not count")
    eq(require("lib.nvim.system.env").get().is_pwsh, false, "system.env: no pwsh")

    -- the listing tool of fs.fast: the fd.exe of the folder is no fd
    local fast = require("lib.nvim.fs.fast")
    seen = {}
    fast.list(project, {}, function() end, function() end)
    for _, program in ipairs(seen) do
      -- (an fd an earlier spec resolved from PATH may be taken; the one of the folder never)
      local path = program:gsub("/", "\\"):lower()
      ok(path ~= "fd", "fs.fast does not start a bare fd")
      ok(not path:find(project:lower(), 1, true), "fs.fast does not start the fd.exe: " .. program)
    end
  end)

  vim.system, vim.fn.jobstart, vim.fn.systemlist, uv.spawn =
    saved.system, saved.jobstart, saved.systemlist, saved.spawn
  uv.chdir(saved.cwd)
  vim.o.shell = saved.shell
  setenv("PATH", saved.path)
  setenv("PATHEXT", saved.pathext)
  setenv("NoDefaultCurrentDirectoryInExePath", saved.no_cwd)
  executable.clear()
  vim.fn.delete(root, "rf")
  assert(ran, problem)
end
