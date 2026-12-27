---@diagnostic disable: need-check-nil
-- TESTS/cross_program_spec.lua -- cross.executable.program: on Windows a file of the current folder is never the
-- program of a bare name. Nothing is started: every file is empty, and the one start that is tried is of a name
-- nothing answers.

return function(H)
  local eq, ok = H.eq, H.ok
  local executable = require("lib.nvim.cross.executable")

  if vim.fn.has("win32") == 0 then
    local argv = { "git", "status" }
    eq(executable.program("git"), "git", "elsewhere a name stays a name")
    eq(executable.argv0("no-such-program"), "no-such-program", "also one nothing answers")
    ok(executable.argv(argv) == argv, "and an argv is the same table")
    H.skipped("the planted files", "only Windows looks into the current folder")
    return
  end

  local uv = vim.uv or vim.loop
  local root = vim.fn.tempname()
  local project, bin, extra = root .. "\\project", root .. "\\bin", root .. "\\extra"
  local files = {
    [project] = { "git.exe", "pwsh.bat", "onlyhere.exe", "npm.cmd", "wrapper.cmd", "sub\\tool.exe" },
    [bin] = { "git.exe", "npm", "npm.cmd", "wrapper.cmd", "dotted.tool.exe" },
    [extra] = { "childonly.exe", "childshim.cmd" },
  }
  for dir, names in pairs(files) do
    vim.fn.mkdir(dir .. "\\sub", "p")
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
  }
  local function setenv(name, value)
    vim.fn.setenv(name, value == nil and vim.NIL or value)
  end

  local ran, problem = pcall(function()
    -- the defaults of Windows: with them Neovim's own lookup starts in the current folder
    vim.o.shell = "cmd.exe"
    setenv("NoDefaultCurrentDirectoryInExePath", nil)
    setenv("PATHEXT", ".COM;.EXE;.BAT;.CMD")
    -- `.` and a relative entry name the current folder or one below it
    setenv("PATH", ".;sub;" .. bin)
    uv.chdir(project)
    executable.clear()

    ---The same file, however it is spelled.
    local function same(got, want, msg)
      eq((got or "nil"):gsub("/", "\\"):lower(), want:gsub("/", "\\"):lower(), msg)
    end

    ok(vim.fn.exepath("pwsh") ~= "", "the premise: Neovim finds the pwsh.bat of the folder")

    same(executable.program("git"), bin .. "\\git.exe", "the one on PATH, not the planted one")
    same(executable.program("git.exe"), bin .. "\\git.exe", "also with its extension")
    same(
      executable.program("npm"),
      bin .. "\\npm.cmd",
      "a script without extension cannot be started"
    )
    same(executable.program("dotted.tool"), bin .. "\\dotted.tool.exe", "a dot in the name")
    eq(executable.program("pwsh"), nil, "only in the folder: none")
    eq(executable.program("onlyhere"), nil, "nor an .exe")
    eq(executable.program("tool"), nil, "nor one of a folder below")

    -- a path the caller spelled out is the caller's
    eq(executable.program(".\\git.exe"), ".\\git.exe", "a relative path")
    eq(executable.program("sub/tool"), "sub/tool", "with a forward slash")
    eq(executable.program(project .. "\\git.exe"), project .. "\\git.exe", "an absolute one")

    -- the argv of a start
    local argv = { "git", "status" }
    local started = executable.argv(argv)
    same(started[1], bin .. "\\git.exe", "argv: the program")
    eq(started[2], "status", "argv: the rest")
    eq(argv[1], "git", "argv: the caller's table is not changed")
    eq(executable.argv("git status"), "git status", "a command string is not an argv")

    -- nothing to be found: a start fails as that of a missing program
    local nowhere = executable.argv0("pwsh")
    ok(nowhere:find("<not on PATH>", 1, true), "argv0 names a path that cannot be: " .. nowhere)
    eq(uv.fs_stat(nowhere), nil, "and there is nothing there")
    local spawned, err = pcall(vim.system, { nowhere })
    eq(spawned, false, "vim.system raises")
    ok(tostring(err):find("ENOENT", 1, true), "as for a missing program: " .. tostring(err))
    spawned, err = pcall(vim.fn.jobstart, { nowhere })
    eq(spawned, false, "jobstart raises")
    ok(tostring(err):find("E475", 1, true), "as for a missing program: " .. tostring(err))

    -- the $PATH of the child
    local env = { Path = extra }
    same(executable.program("childonly", { env = env }), extra .. "\\childonly.exe", "of the child")
    eq(executable.program("childshim", { env = env }), nil, "libuv searches no .cmd there")
    same(executable.program("git", { env = env }), bin .. "\\git.exe", "one's own PATH first")

    -- uv.spawn: .com and .exe, on the PATH of the child when it names one
    eq(executable.program("wrapper", { uv = true }), nil, "uv.spawn starts no .cmd by name")
    same(executable.program("wrapper"), bin .. "\\wrapper.cmd", "vim.system does")
    same(executable.program("git", { uv = true }), bin .. "\\git.exe", "uv: from PATH")
    eq(executable.program("git", { uv = true, env = { "PATH=" .. extra } }), nil, "uv: child PATH")

    -- the lookups beside it
    executable.clear()
    eq(executable.exists("pwsh"), false, "exists: not for a file of the folder alone")
    eq(executable.path("onlyhere"), nil, "path: none")
    eq(executable.installed("pwsh"), false, "installed: neither")
    same(executable.path("git"), bin .. "\\git.exe", "path: the one on PATH")
    eq(executable.installed("git"), true, "installed: one on PATH")

    -- the current folder is one like any other when PATH names it in full
    setenv("PATH", project .. ";" .. bin)
    same(executable.program("onlyhere"), project .. "\\onlyhere.exe", "a folder of PATH")

    -- cached per PATH; a file that is gone is looked up again
    setenv("PATH", extra .. ";" .. bin)
    same(executable.program("git"), bin .. "\\git.exe", "another PATH, asked again")
    vim.fn.writefile({}, extra .. "\\git.exe")
    same(executable.program("git"), bin .. "\\git.exe", "the answer is kept")
    executable.clear("git")
    same(executable.program("git"), extra .. "\\git.exe", "until it is cleared")
    vim.fn.delete(extra .. "\\git.exe")
    same(executable.program("git"), bin .. "\\git.exe", "or the file is gone")

    -- usable where vim.env and most of vim.fn are not
    local done, from_loop
    local timer = uv.new_timer()
    timer:start(0, 0, function()
      done = { pcall(executable.argv0, "npm") }
      from_loop = vim.in_fast_event()
      timer:close()
    end)
    vim.wait(2000, function()
      return done ~= nil
    end)
    eq(from_loop, true, "asked in a fast event")
    eq(done[1], true, "and it answers: " .. tostring(done[2]))
  end)

  uv.chdir(saved.cwd)
  vim.o.shell = saved.shell
  setenv("PATH", saved.path)
  setenv("PATHEXT", saved.pathext)
  setenv("NoDefaultCurrentDirectoryInExePath", saved.no_cwd)
  executable.clear()
  vim.fn.delete(root, "rf")
  assert(ran, problem)
end
