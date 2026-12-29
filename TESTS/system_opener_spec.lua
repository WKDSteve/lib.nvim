-- TESTS/system_opener_spec.lua -- fs.open.url.system_opener: on Windows and WSL a target never goes through a program
-- that reads it as command text (cmd.exe, wslview). Nothing is started: jobstart, vim.system and vim.ui.open are replaced.
---@diagnostic disable: missing-fields, duplicate-set-field

return function(H)
  local ok = H.ok
  local function eq(got, want, msg)
    H.eq(vim.inspect(got), vim.inspect(want), msg)
  end
  local real = { jobstart = vim.fn.jobstart, system = vim.system, ui_open = vim.ui.open }
  local names = { "is_windows", "is_wsl", "is_macos" }
  local saved = {}
  for _, name in ipairs(names) do
    saved[name] = package.loaded["lib.nvim.cross.platform." .. name]
  end
  local real_has, real_executable = vim.fn.has, vim.fn.executable

  local argvs, ui_calls
  local function on(os_name)
    argvs, ui_calls = {}, 0
    for _, name in ipairs(names) do
      package.loaded["lib.nvim.cross.platform." .. name] = function()
        return name == "is_" .. os_name
      end
    end
    vim.fn.has = function(f)
      if f == "win32" then
        return os_name == "windows" and 1 or 0
      elseif f == "unix" then
        return os_name ~= "windows" and 1 or 0
      elseif f == "macunix" or f == "mac" then
        return 0
      end
      return real_has(f)
    end
  end
  vim.fn.executable = function()
    return 1
  end
  local role = vim.env.NVIM_MACHINE_ROLE
  vim.env.NVIM_MACHINE_ROLE = nil
  vim.fn.jobstart = function(argv, o)
    -- the program without its folder
    argvs[#argvs + 1] = vim.list_extend({ argv[1]:match("[^/\\]*$") }, argv, 2)
    if o and o.on_exit then
      o.on_exit(1, 0)
    end
    return 1
  end
  vim.system = function(argv)
    argvs[#argvs + 1] = argv
    return { pid = 1 }
  end
  vim.ui.open = function(url)
    ui_calls = ui_calls + 1
    argvs[#argvs + 1] = { "ui.open", url }
    return {}
  end

  local okrun, err = pcall(function()
    local open = require("lib.nvim.fs.open.url.system_opener").open
    local urls = {
      "https://example.com/a?b=1&c=%3F#d",
      "https://example.com/ü?q=a|b^c",
      "https://example.com/$(x)`y`",
    }
    for _, os_name in ipairs({ "windows", "wsl" }) do
      for _, url in ipairs(urls) do
        for _, cfg in ipairs({ {}, { prefer_ui_open = false }, { on_exit = function() end } }) do
          on(os_name)
          ok(open(url, cfg), os_name .. ": dispatched")
          eq(#argvs, 1, os_name .. ": one program")
          eq(argvs[1], { "rundll32.exe", "url.dll,FileProtocolHandler", url }, os_name)
          eq(ui_calls, 0, os_name .. ": vim.ui.open is not asked")
        end
      end
    end

    for _, os_name in ipairs({ "windows", "wsl", "linux" }) do
      for _, url in ipairs({ "mailto:a@example.com", "HTTPS://example.com", "file:///C:/a%20b.pdf" }) do
        on(os_name)
        ok(open(url), os_name .. ": opens " .. url)
        eq(argvs[1][#argvs[1]], url, os_name .. ": unchanged")
      end
      local refused = { "ssh://host", "Foo-Bar:x", "vscode://file/x", " https://example.com" }
      vim.list_extend(refused, { "\nhttps://example.com", "\1foo:x", "" })
      for _, url in ipairs(refused) do
        for _, cfg in ipairs({ {}, { prefer_ui_open = false, open_cmd_wsl = { "x", "<url>" } } }) do
          on(os_name)
          local opened, why = open(url, cfg)
          eq(opened, false, os_name .. ": refuses " .. vim.inspect(url))
          ok(type(why) == "string" and why ~= "", "and says why")
          eq(#argvs, 0, "nothing is started")
        end
      end
    end

    -- a drive is no scheme, and a path goes the way of a path
    on("windows")
    ok(open("C:\\dir\\a & b.pdf"), "a path is opened")
    eq(argvs[1][1], "rundll32.exe", "by rundll32")
    eq(argvs[1][3]:sub(-10), "\\a & b.pdf", "under its name")
    eq(#argvs[1], 3, "as one argument")

    on("windows")
    eq((open(urls[1], { enable_windows_opener = false })), false, "windows: switched off")
    eq(#argvs, 0, "and nothing is started")

    on("wsl")
    open(urls[1], { open_cmd_wsl = { "my-open", "<url>" } })
    eq(argvs[1], { "my-open", urls[1] }, "wsl: the configured command")

    on("linux")
    open(urls[1])
    eq(argvs[1], { "ui.open", urls[1] }, "linux: vim.ui.open as before")
    on("linux")
    open(urls[1], { prefer_ui_open = false })
    eq(argvs[1], { "xdg-open", urls[1] }, "linux: xdg-open as before")

    -- the configured command is a setting: it stays as it is, for the next target
    on("linux")
    local cfg = { prefer_ui_open = false, open_cmd_unix = { "my-open", "<url>" } }
    open(urls[1], cfg)
    open(urls[2], cfg)
    eq(argvs[2], { "my-open", urls[2] }, "linux: the second target is opened, not the first again")
    eq(cfg.open_cmd_unix, { "my-open", "<url>" }, "... and the setting is unchanged")

    -- a file whose name starts with a dash is a file, not an option of the program
    on("linux")
    open("-n.pdf", { prefer_ui_open = false })
    eq(argvs[1], { "xdg-open", "./-n.pdf" }, "linux: a name with a dash in front")
    on("linux")
    open("-n.pdf")
    -- the whole path: vim.ui.open takes a "./" away (system_opener_ui_open_spec.lua runs the real one)
    local whole = vim.fs.normalize(vim.fn.getcwd(), { expand_env = false }) .. "/-n.pdf"
    eq(argvs[1], { "ui.open", whole }, "linux: ... also for vim.ui.open")

    -- a program that is not there: an answer, not an error out of the call
    on("linux")
    H.with_patched(vim.fn, "jobstart", function()
      error("Vim:E475: Invalid value for argument cmd: 'my-open' is not executable")
    end, function()
      for _, on_exit in ipairs({ false, function() end }) do
        cfg.on_exit = on_exit or nil
        local opened, why = open(urls[1], cfg)
        eq(opened, false, "linux: a missing program is reported")
        eq(why, "could not start my-open", "... by name")
      end
    end)
  end)

  vim.env.NVIM_MACHINE_ROLE = role
  vim.fn.has, vim.fn.executable = real_has, real_executable
  vim.fn.jobstart, vim.system, vim.ui.open = real.jobstart, real.system, real.ui_open
  for _, name in ipairs(names) do
    package.loaded["lib.nvim.cross.platform." .. name] = saved[name]
  end
  if not okrun then
    error(err, 0)
  end
end
