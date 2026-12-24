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
  local RUNDLL, EXPLORER = ROOT .. "\\System32\\rundll32.exe", ROOT .. "\\explorer.exe"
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
    for _, role in ipairs({ false, "", "server", "workstations", " " }) do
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

    -- the workstation, however it is written; the role changes between two calls
    for _, role in ipairs({ "workstation", "Workstation", "WORKSTATION" }) do
      local env = { NVIM_MACHINE_ROLE = role, SystemRoot = ROOT }
      eq(
        started("windows", env, file),
        { EXPLORER, win(file) },
        role .. ": a file, as one argument"
      )
      eq(
        started("windows", env, dir .. "/a, b/"),
        { EXPLORER, win(dir .. "/a, b") },
        role .. ": a folder"
      )
      for _, url in ipairs(URLS) do
        eq(started("windows", env, url), { RUNDLL, HANDLER, url }, role .. ": " .. url)
      end
      for _, bad in ipairs({ 'a"b.txt', "a\nb.txt" }) do
        local argv, why = started("windows", env, dir .. "/" .. bad)
        eq(argv, nil, role .. ": refused " .. vim.inspect(bad))
        ok(type(why) == "string" and why ~= "", "with a message")
      end
    end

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
        { mount .. "/explorer.exe", "W:" .. win(file) },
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
