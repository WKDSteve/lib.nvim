-- TESTS/cross_open_default_names_spec.lua -- cross.open_default opens what the target names: a name with a
-- dash in front is no option of the opener, and the value of a variable never gets into an address, a share or
-- the name of an existing file. The system is simulated and the opener a stand-in; nothing is started.

return function(H)
  local function eq(got, want, message)
    H.eq(vim.inspect(got), vim.inspect(want), message)
  end
  local open_default = require("lib.nvim.cross.open_default")
  local run = require("lib.nvim.cross.run")
  local wslpath = require("lib.nvim.cross.fs.wslpath")

  local system
  local saved = {}
  for _, name in ipairs({ "windows", "wsl", "macos" }) do
    local module = "lib.nvim.cross.platform.is_" .. name
    saved[module] = package.loaded[module] or false
    package.loaded[module] = function()
      return system == name
    end
  end
  local role = vim.env.NVIM_MACHINE_ROLE
  vim.env.NVIM_MACHINE_ROLE = nil

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  dir = vim.fs.normalize(assert(vim.uv.fs_realpath(dir)))
  local cwd = assert(vim.uv.cwd())

  local argv ---@type string[]
  local asked ---@type string|nil  the path wslpath was asked for
  ---The arguments the opener gets for `target`, without the program.
  ---@param on "macos"|"linux"|"wsl"|"windows"
  ---@param target string
  ---@param opts? table
  ---@return string[]
  local function arguments(on, target, opts)
    system, argv, asked = on, {}, nil
    local opened, why = open_default(target, opts)
    H.ok(opened, on .. ": dispatched: " .. target .. ": " .. tostring(why))
    local program = assert(argv[1], "nothing was started"):match("[^/\\]*$")
    local wanted = { macos = "open", linux = "xdg-open", windows = "rundll32.exe" }
    eq(program, wanted[on] or program, on .. ": the program")
    return vim.list_slice(argv, 2)
  end
  ---@param path string
  ---@return string[]
  local function windows(path)
    return { "url.dll,FileProtocolHandler", (path:gsub("/", "\\")) }
  end

  local to_win -- what the stand-in for wslpath answers
  local function body()
    for _, name in ipairs({ "-a.md", "-R", "--args", "~$LIB_NAMES.md", "$LIB_NAMES.md", "val.md" }) do
      vim.fn.writefile({ name }, dir .. "/" .. name)
    end

    -- a dash in front
    for _, on in ipairs({ "macos", "linux" }) do
      for _, name in ipairs({ "-a.md", "-R", "--args", "-gone.md" }) do
        eq(arguments(on, name), { "./" .. name }, on .. ": a file, not an option")
      end
      eq(arguments(on, "$LIB_NAMES_DASH"), { "./-R" }, on .. ": ... also out of a variable")
      eq(arguments(on, "-R", { literal = true }), { dir .. "/-R" }, on .. ": a literal name")
      eq(arguments(on, "./-R"), { "./-R" }, on .. ": a path that is one already")
      eq(arguments(on, "val.md"), { "val.md" }, on .. ": another relative path as it is")
      eq(arguments(on, dir .. "/-R"), { dir .. "/-R" }, on .. ": an absolute one, too")
    end
    eq(arguments("windows", "-R"), windows(dir .. "/-R"), "windows: a path is absolute")
    eq(arguments("windows", "/-R")[2]:sub(-3), "\\-R", "windows: ... below the root, too")
    to_win = "C:\\x\\-R"
    eq(arguments("wsl", "-R"), { "url.dll,FileProtocolHandler", to_win }, "wsl: the converted path")
    eq(asked, "./-R", "wsl: no option of wslpath")
    to_win = nil
    eq(arguments("wsl", "-R"), { "./-R" }, "wsl: nor of xdg-open")
    eq(argv[1], "xdg-open", "wsl: ... which opens what Windows has no path for")

    -- another computer never gets the value of a variable
    local forms = { "$LIB_NAMES", "${LIB_NAMES}", "%LIB_NAMES%" }
    for _, form in ipairs(forms) do
      for _, url in ipairs({ "https://example.com/?q=", "file://host/share/", "www.example.com/" }) do
        for _, on in ipairs({ "macos", "linux", "wsl", "windows" }) do
          local got = arguments(on, url .. form)
          eq(got[#got], url .. form, on .. ": a URL")
        end
      end
      for _, text in ipairs({ "<https://example.com/", "\\\\host.invalid\\" }) do
        eq(arguments("macos", text .. form), { text .. form }, "macos: " .. text)
        eq(arguments("linux", text .. form), { text .. form }, "linux: " .. text)
        eq(arguments("wsl", text .. form), { text .. form }, "wsl: " .. text)
        eq(asked, text .. form, "wsl: ... also for wslpath")
      end
    end

    -- a file that is there, with "~" as the first character of its name
    eq(arguments("windows", "~$LIB_NAMES.md"), windows(dir .. "/~$LIB_NAMES.md"), "windows: ~$NAME")
    eq(arguments("macos", "~$LIB_NAMES.md"), { "~$LIB_NAMES.md" }, "macos: ~$NAME")
    eq(arguments("windows", "$LIB_NAMES.md"), windows(dir .. "/$LIB_NAMES.md"), "windows: $NAME")

    -- what was typed is expanded as before
    vim.uv.fs_unlink(dir .. "/$LIB_NAMES.md")
    for _, form in ipairs(forms) do
      local typed = dir .. "/" .. form .. ".md"
      eq(arguments("windows", typed), windows(dir .. "/val.md"), "windows: a local path")
      eq(arguments("macos", typed), { dir .. "/val.md" }, "macos: a local path")
      eq(arguments("linux", typed), { dir .. "/val.md" }, "linux: a local path")
    end
    local drive = arguments("windows", "C://gone/$LIB_NAMES")[2]
    eq(drive:sub(-9), "\\gone\\val", "windows: a drive with two separators is no address")
    H.with_patched(vim.uv, "os_homedir", function()
      return dir
    end, function()
      eq(arguments("macos", "~/$LIB_NAMES.md"), { dir .. "/val.md" }, "macos: below ~")
      eq(arguments("windows", "~/$LIB_NAMES.md"), windows(dir .. "/val.md"), "windows: below ~")
    end)
    if vim.fn.has("win32") == 0 then
      eq(arguments("linux", "//gone/$LIB_NAMES"), { "//gone/val" }, "linux: // is no share")
    end
  end

  vim.env.LIB_NAMES, vim.env.LIB_NAMES_DASH = "val", "-R"
  local passed, err = pcall(function()
    vim.uv.chdir(dir)
    H.with_patched(run, "run_detached", function(cmd)
      argv = cmd
      return true
    end, function()
      H.with_patched(vim.fn, "executable", function()
        return 1
      end, function()
        H.with_patched(wslpath, "to_win", function(path)
          asked = path
          return to_win
        end, body)

        -- a share; on real Windows `:p` would look for the host in the network
        if vim.fn.has("win32") == 1 then
          print("n/a  a share on Windows: the look at it would leave this computer")
          return
        end
        for _, form in ipairs({ "$LIB_NAMES", "${LIB_NAMES}", "%LIB_NAMES%" }) do
          for _, share in ipairs({ "\\\\host.invalid\\", "//host.invalid/" }) do
            local got = arguments("windows", share .. form)[2]
            eq(got:sub(-#form - 1), "\\" .. form, "windows: the name behind " .. share)
          end
        end
      end)
    end)
  end)

  vim.uv.chdir(cwd)
  vim.env.LIB_NAMES, vim.env.LIB_NAMES_DASH, vim.env.NVIM_MACHINE_ROLE = nil, nil, role
  for module, value in pairs(saved) do
    package.loaded[module] = value or nil
  end
  vim.fn.delete(dir, "rf")
  if not passed then
    error(err, 0)
  end
end
