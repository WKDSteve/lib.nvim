---@diagnostic disable: need-check-nil, duplicate-set-field, missing-fields
-- TESTS/planted_runners_spec.lua -- the runners of lib.nvim start the program of $PATH, never a file of the current
-- folder (Windows looks there first). Nothing is started: vim.system, jobstart and uv.spawn only record what they are
-- given, and every file is empty.

return function(H)
  local eq, ok = H.eq, H.ok

  if vim.fn.has("win32") == 0 then
    H.skipped("the runners and the planted files", "only Windows looks into the current folder")
    return
  end

  local uv = vim.uv or vim.loop
  local executable = require("lib.nvim.cross.executable")
  local root = vim.fn.tempname()
  local project, bin = root .. "\\project", root .. "\\bin"
  local planted = { "git.exe", "pwsh.bat", "powershell.exe", "cmd.exe", "npm.exe" }
  local installed = { "git.exe", "powershell.exe", "cmd.exe", "npm.cmd" }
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
        return { code = 0, signal = 0, stdout = "", stderr = "" }
      end,
      is_closing = function()
        return true
      end,
      kill = function() end,
    }
    vim.system = function(cmd)
      seen[#seen + 1] = cmd[1]
      return job
    end
    vim.fn.jobstart = function(cmd)
      seen[#seen + 1] = cmd[1]
      return -1
    end
    uv.spawn = function(file)
      seen[#seen + 1] = file
      return nil, "ENOENT: no such file or directory"
    end

    ---`start` starts exactly the file `want` of the bin folder, or with `want` nil a path that cannot exist.
    ---@param label string
    ---@param want string|nil
    ---@param start fun()
    local function starts(label, want, start)
      seen = {}
      start()
      eq(#seen, 1, label .. ": one start")
      local got = seen[1]:gsub("/", "\\")
      if want then
        eq(got:lower(), (bin .. "\\" .. want):gsub("/", "\\"):lower(), label)
      else
        ok(got:find("<not on PATH>", 1, true), label .. ": nothing to be started, got " .. got)
      end
    end

    local run_argv = require("lib.nvim.cross.run_argv")
    local argv = { "git", "status" }
    starts("run_blocking", "git.exe", function()
      run_argv.run_blocking(argv)
    end)
    starts("run_blocking_captured", "git.exe", function()
      run_argv.run_blocking_captured(argv)
    end)
    starts("run_blocking_result", "git.exe", function()
      run_argv.run_blocking_result(argv)
    end)
    starts("run_async_captured", "git.exe", function()
      run_argv.run_async_captured(argv, function() end)
    end)
    starts("run_blocking_result: only in the folder", nil, function()
      run_argv.run_blocking_result({ "pwsh" })
    end)
    eq(argv[1], "git", "the caller's argv is not changed")

    local run = require("lib.nvim.cross.run")
    starts("run.run", "powershell.exe", function()
      run.run("echo", function() end)
    end)
    starts("run.run_blocking", "powershell.exe", function()
      run.run_blocking("echo")
    end)
    starts("run.run_detached", "git.exe", function()
      run.run_detached(argv)
    end)

    local system_job = require("lib.nvim.system.job")
    local spec = { command = "git", args = { "status" } }
    starts("system.job.start", "git.exe", function()
      system_job.start(spec)
    end)
    starts("system.job.start_blocking", "git.exe", function()
      system_job.start_blocking(spec)
    end)
    starts("system.job.chain", "git.exe", function()
      system_job.chain({ spec }, function() end)
    end)

    local err
    starts("terminal.spawn", "git.exe", function()
      local _, why = require("lib.nvim.terminal.spawn").spawn({ argv = argv })
      err = why
    end)
    eq(err, "failed to start git", "its message keeps the name")

    local capture = require("lib.nvim.cross.uv.spawn_capture")
    local stream = require("lib.nvim.cross.uv.spawn_stream")
    starts("spawn_capture", "git.exe", function()
      capture(argv, {}, function() end)
    end)
    starts("spawn_stream", "git.exe", function()
      stream(argv, {}, function() end, function() end)
    end)
    -- uv.spawn never took a .cmd for a bare name, and it does not start now
    starts("spawn_capture: a batch file is not found by name", nil, function()
      capture({ "npm" }, {}, function() end)
    end)

    starts("spawn_command", "cmd.exe", function()
      require("lib.nvim.cross.uv.spawn_command").spawn_project_command("echo", {})
    end)
    starts("spawn_shell_command", "cmd.exe", function()
      require("lib.nvim.cross.uv.spawn_shell_command")("echo", {}, {})
    end)

    -- the batch file that is started is the one that is judged: the folder has an npm.exe, PATH an npm.cmd
    local allowed = require("lib.nvim.cross.batch_argv").check({ "npm", "a&b" })
    eq(allowed, false, "batch_argv judges the npm.cmd of PATH")
  end)

  vim.system, vim.fn.jobstart, uv.spawn = saved.system, saved.jobstart, saved.spawn
  uv.chdir(saved.cwd)
  vim.o.shell = saved.shell
  setenv("PATH", saved.path)
  setenv("PATHEXT", saved.pathext)
  setenv("NoDefaultCurrentDirectoryInExePath", saved.no_cwd)
  executable.clear()
  vim.fn.delete(root, "rf")
  assert(ran, problem)
end
