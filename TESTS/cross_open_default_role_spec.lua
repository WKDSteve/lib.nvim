-- TESTS/cross_open_default_role_spec.lua -- cross.open_default on Windows and WSL: `NVIM_MACHINE_ROLE` decides on every
-- call whether explorer.exe or rundll32.exe opens a file or folder, a URL always goes to rundll32.exe. Each program is
-- started by its full path. Nothing is started here.

return function(H)
  local ok = H.ok
  local function eq(got, want, message)
    H.eq(vim.inspect(got), vim.inspect(want), message)
  end
  local open_default = require("lib.nvim.cross.open_default")
  local run = require("lib.nvim.cross.run")
  local windows = require("lib.nvim.cross.open_default.windows")

  ---The argv `target` starts, nil when it is refused.
  ---@param os_name "windows"|"wsl"
  ---@param env table<string, string|false>  # not named or false: not set
  ---@param target string
  ---@return string[]|nil argv
  ---@return string|nil why
  local function started(os_name, env, target)
    local argv, opened, why
    local patches = {
      {
        vim.uv,
        "spawn",
        function(cmd, opts)
          ok(opts.verbatim, "the arguments go as they are")
          argv = vim.list_extend({ cmd }, opts.args)
          return { unref = function() end }
        end,
      },
      {
        run,
        "run_detached",
        function(cmd)
          argv = cmd
          return true
        end,
      },
      {
        require("lib.nvim.cross.fs.wslpath"),
        "to_win",
        function(path)
          return "W:" .. path:gsub("/", "\\")
        end,
      },
    }
    for _, name in ipairs({ "is_windows", "is_wsl", "is_macos" }) do
      patches[#patches + 1] = {
        package.loaded,
        "lib.nvim.cross.platform." .. name,
        function()
          return name == "is_" .. os_name
        end,
      }
    end
    for _, name in ipairs({ "NVIM_MACHINE_ROLE", "SystemRoot", "windir" }) do
      patches[#patches + 1] = { vim.env, name, env[name] or nil }
    end
    if env.PATH then
      patches[#patches + 1] = { vim.env, "PATH", env.PATH }
    end
    local function with(index)
      local patch = patches[index]
      if not patch then
        opened, why = open_default(target)
        return
      end
      H.with_patched(patch[1], patch[2], patch[3], function()
        with(index + 1)
      end)
    end
    with(1)
    eq(opened, argv ~= nil, target .. ": the answer says whether something was started")
    return argv, why
  end

  local ROOT = "D:\\Win Dir"
  local RUNDLL = ROOT .. "\\System32\\rundll32.exe"
  local HANDLER = "url.dll,FileProtocolHandler"
  local URLS = {
    "https://example.com/plain",
    "https://example.com/?a=1&b=2",
    "file:///C:/dir/a%20b.txt",
  }

  local dir = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/role"
  vim.fn.mkdir(dir .. "/a, b", "p")
  local file = dir .. "/a, b/c & d %1.txt"
  vim.fn.writefile({ "x" }, file)
  ---@param path string
  local function win(path)
    return (path:gsub("/", "\\"))
  end

  local done, err = pcall(function()
    -- every role but the workstation
    for _, role in ipairs({ false, "", "server", "workstations", " ", "work station" }) do
      local env = { NVIM_MACHINE_ROLE = role, SystemRoot = ROOT }
      local name = "role " .. vim.inspect(role) .. ": "
      eq(started("windows", env, file), { RUNDLL, HANDLER, win(file) }, name .. "a file")
      eq(
        started("windows", env, dir .. "/a, b/"),
        { RUNDLL, HANDLER, win(dir .. "/a, b") },
        name .. "a folder"
      )
      for _, url in ipairs(URLS) do
        eq(started("windows", env, url), { RUNDLL, HANDLER, url }, name .. url)
      end
    end

    -- the workstation, however it is written (machine.lua ignores case and surrounding blanks); the role
    -- changes between two calls
    for _, role in ipairs({
      "workstation",
      "Workstation",
      "WORKSTATION",
      "workstation ",
      " WorkStation",
      "\tWORKSTATION\r\n",
    }) do
      local env = { NVIM_MACHINE_ROLE = role, SystemRoot = "D:\\Win" }
      eq(
        started("windows", env, file),
        { "D:\\Win\\explorer.exe", '"' .. win(file) .. '"' },
        role .. ": a file, in quotes"
      )
      eq(
        started("windows", env, dir .. "/a, b/"),
        { "D:\\Win\\explorer.exe", '"' .. win(dir .. "/a, b") .. '"' },
        role .. ": a folder"
      )
      for _, url in ipairs(URLS) do
        eq(
          started("windows", env, url),
          { "D:\\Win\\System32\\rundll32.exe", HANDLER, url },
          role .. ": " .. url
        )
      end
      for _, bad in ipairs({ 'a"b.txt', "a\nb.txt" }) do
        local argv, why = started("windows", env, dir .. "/" .. bad)
        eq(argv, nil, role .. ": refused " .. vim.inspect(bad))
        ok(type(why) == "string" and why ~= "", "with a message")
      end
    end
    eq(
      started("windows", { NVIM_MACHINE_ROLE = "workstation", SystemRoot = ROOT }, file),
      { RUNDLL, HANDLER, win(file) },
      "a folder of Windows with a blank: nothing would quote the name of the program"
    )

    -- the role may be asked in a fast event, where `vim.env` raises E5560
    local machine_role = require("lib.nvim.cross.machine_role")
    H.with_patched(vim.env, "NVIM_MACHINE_ROLE", " Workstation ", function()
      eq(machine_role.get(), "workstation", "the role, trimmed and lowercased")
      local asked, got
      local timer = assert(vim.uv.new_timer())
      timer:start(0, 0, function()
        timer:close()
        asked, got = pcall(machine_role.is_workstation)
      end)
      vim.wait(1000, function()
        return asked ~= nil
      end)
      eq({ asked, got }, { true, true }, "in a fast event")
    end)

    -- the exact argument of explorer.exe, and what WSL starts for the same path
    H.with_patched(vim.env, "NVIM_MACHINE_ROLE", "workstation", function()
      H.with_patched(vim.env, "PATH", "", function()
        for path, want in pairs({
          ["C:\\a,b"] = '"C:\\a,b"',
          ["C:\\a, b"] = '"C:\\a, b"',
          ["C:\\a b"] = '"C:\\a b"',
          ["C:\\ab"] = '"C:\\ab"',
          ["C:\\100%\\%TEMP%"] = '"C:\\100%\\%TEMP%"',
          ["C:\\a&b"] = '"C:\\a&b"',
          ["C:\\a,b\\"] = '"C:\\a,b"',
          ["C:\\"] = "C:\\",
          ["\\\\srv\\a,b\\c d"] = '"\\\\srv\\a,b\\c d"',
          ["\\\\srv\\share\\"] = '"\\\\srv\\share"',
        }) do
          local argv, _, verbatim = windows.argv(path, true, false)
          eq(argv and argv[2], want, "explorer.exe: " .. path)
          eq({ #argv, verbatim }, { 2, true }, path .. ": one argument, its own quotes")
          local plain = path:gsub("([^:\\])\\$", "%1")
          argv, _, verbatim = windows.argv(path, true, true)
          eq(
            argv,
            path:find(",", 1, true) and { "rundll32.exe", HANDLER, plain }
              or { "explorer.exe", plain },
            "wsl: " .. path
          )
          eq(verbatim, nil, "wsl quotes by itself")
        end
      end)
    end)

    -- the exit code arrives on the main loop, a failed start is an answer
    local function start(spawn, on_exit)
      local opened, why
      H.with_patched(vim.uv, "spawn", spawn, function()
        opened, why = windows.start({ "explorer.exe", '"C:\\a,b"' }, on_exit)
      end)
      return opened, why
    end
    local code, fast, closed
    local opened = start(function(_, _, on_exit)
      local timer = assert(vim.uv.new_timer())
      timer:start(0, 0, function()
        timer:close()
        on_exit(1, 0)
      end)
      return {
        unref = function() end,
        is_closing = function()
          return false
        end,
        close = function()
          closed = true
        end,
      }
    end, function(got)
      code, fast = got, vim.in_fast_event()
    end)
    ok(opened, "started")
    vim.wait(1000, function()
      return code ~= nil
    end)
    eq({ code, fast, closed }, { 1, false, true }, "on_exit")
    local why
    opened, why = start(function()
      return nil, "ENOENT: no such file or directory"
    end)
    eq(opened, false, "a failed start")
    ok(why and why:find("ENOENT", 1, true), "says why")

    -- the folder of Windows: no drive is assumed
    local url = URLS[1]
    local bare = { "rundll32.exe", HANDLER, url }
    eq(
      started("windows", { windir = "E:/W/" }, url)[1],
      "E:\\W\\System32\\rundll32.exe",
      "windir is second"
    )
    eq(started("windows", {}, url), bare, "neither variable: the bare name")
    eq(started("windows", { SystemRoot = "Win" }, url), bare, "a relative folder is none")
    eq(started("wsl", { PATH = "/usr/bin" }, url), bare, "wsl: Windows is not on the search path")
    if vim.fn.has("win32") == 0 then
      local mount = dir .. "/WINDOWS"
      vim.fn.mkdir(mount .. "/System32", "p")
      for _, name in ipairs({ "/System32/rundll32.exe", "/explorer.exe" }) do
        vim.fn.writefile({}, mount .. name)
        vim.uv.fs_chmod(mount .. name, 493) -- 0755
      end
      local env = { PATH = "/usr/bin:" .. mount .. "/System32" }
      eq(
        started("wsl", env, file),
        { mount .. "/System32/rundll32.exe", HANDLER, "W:" .. win(file) },
        "wsl"
      )
      env.NVIM_MACHINE_ROLE = "workstation"
      eq(
        started("wsl", env, file),
        { mount .. "/System32/rundll32.exe", HANDLER, "W:" .. win(file) },
        "wsl: the workstation, a comma in the path"
      )
      local plain = dir .. "/a b.txt"
      vim.fn.writefile({ "x" }, plain)
      eq(
        started("wsl", env, plain),
        { mount .. "/explorer.exe", "W:" .. win(plain) },
        "wsl: the workstation"
      )
      eq(started("wsl", env, url)[1], mount .. "/System32/rundll32.exe", "wsl: a URL there")
    end
  end)
  vim.fn.delete(dir, "rf")
  if not done then
    error(err, 0)
  end
end
