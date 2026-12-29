-- TESTS/cross_reveal_names_spec.lua -- cross.reveal_in_fm shows what the target names: a name with a dash in
-- front is no option of a file manager or of wslpath, and the value of a variable gets neither into a share nor
-- into the name of an existing file. The system is simulated and every start replaced; nothing is started.

return function(H)
  local function eq(got, want, message)
    H.eq(vim.inspect(got), vim.inspect(want), message)
  end
  local reveal = require("lib.nvim.cross.reveal_in_fm")
  local run = require("lib.nvim.cross.run")
  local run_argv = require("lib.nvim.cross.run_argv")
  local windows = require("lib.nvim.cross.open_default.windows")
  local executable = require("lib.nvim.cross.executable")

  local system
  local saved = {}
  for _, name in ipairs({ "windows", "wsl", "macos" }) do
    local module = "lib.nvim.cross.platform.is_" .. name
    saved[module] = package.loaded[module] or false
    package.loaded[module] = function()
      return system == name
    end
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/-d", "p")
  dir = vim.fs.normalize(assert(vim.uv.fs_realpath(dir)))
  local cwd = assert(vim.uv.cwd())
  for _, name in ipairs({ "-a.md", "-d/b.md", "$LIB_REVEAL.md", "val.md" }) do
    vim.fn.writefile({ name }, dir .. "/" .. name)
  end

  local argv, converted ---@type string[]|nil, string[]|nil
  ---@param on "macos"|"linux"|"wsl"|"windows"
  ---@param target string
  ---@param opts? table
  ---@return string[]
  local function started(on, target, opts)
    system, argv, converted = on, nil, nil
    local opened, why = reveal(target, opts)
    H.ok(opened, on .. ": " .. target .. ": " .. tostring(why))
    return assert(argv, "nothing was started")
  end
  local parent = { reveal = false }

  local function body()
    -- a dash in front
    eq(started("macos", "-a.md"), { "open", "-R", "./-a.md" }, "macos: a file")
    eq(started("macos", "-d"), { "open", "./-d" }, "macos: a folder")
    eq(started("macos", "-d/b.md", parent), { "open", "./-d" }, "macos: the folder of a file")
    eq(started("macos", "-a.md", parent), { "open", "." }, "macos: ... the current one")
    eq(started("linux", "-a.md"), { "nautilus", "./-a.md" }, "linux: a file")
    eq(started("linux", "-d"), { "xdg-open", "./-d" }, "linux: a folder")
    eq(started("linux", "-d/b.md", parent), { "xdg-open", "./-d" }, "linux: the folder of a file")
    eq(started("linux", "-a.md", { command = "fm" }), { "fm", "./-a.md" }, "a configured command")
    eq(started("wsl", "-d"), { "xdg-open", "./-d" }, "wsl: no Windows path")
    eq(converted, { "wslpath", "-w", "./-d" }, "wsl: ... and no option of wslpath")
    local wslpath = require("lib.nvim.cross.fs.wslpath")
    wslpath.to_win("-d")
    eq(converted, { "wslpath", "-w", "./-d" }, "wslpath: also for its other callers")
    wslpath.to_unix("C:\\-d")
    eq(converted, { "wslpath", "-u", "C:\\-d" }, "wslpath: ... and a whole path as it is")
    eq(started("windows", "-d"), { "explorer.exe", '".\\-d"' }, "windows: a folder")
    eq(started("windows", "-a.md"), { "explorer.exe", '/select,".\\-a.md"' }, "windows: a file")
    eq(started("macos", dir .. "/-d"), { "open", dir .. "/-d" }, "a whole path as it is")
    eq(started("macos", "val.md"), { "open", "-R", "val.md" }, "another relative one, too")

    -- a file that is there keeps its name, what was typed is expanded
    H.with_patched(vim.uv, "os_homedir", function()
      return dir
    end, function()
      local file = dir .. "/$LIB_REVEAL.md"
      for _, target in ipairs({ "~/$LIB_REVEAL.md", file }) do
        eq(started("macos", target), { "open", "-R", file }, "macos: " .. target)
      end
      vim.uv.fs_unlink(file)
      for _, target in ipairs({ "~/$LIB_REVEAL.md", file, "~/%LIB_REVEAL%.md" }) do
        eq(started("macos", target), { "open", "-R", dir .. "/val.md" }, "typed: " .. target)
      end
    end)

    -- a share never gets the value; a real Windows would look for the host
    if vim.fn.has("win32") == 1 then
      print("n/a  a share on Windows: the look at it would leave this computer")
      return
    end
    for _, form in ipairs({ "$LIB_REVEAL", "${LIB_REVEAL}", "%LIB_REVEAL%" }) do
      for _, share in ipairs({ "\\\\host.invalid\\", "//host.invalid/" }) do
        local want = '"\\\\host.invalid\\' .. form .. '"'
        eq(started("windows", share .. form), { "explorer.exe", want }, "windows: " .. share)
      end
    end
  end

  vim.env.LIB_REVEAL = "val"
  local passed, err = pcall(function()
    vim.uv.chdir(dir)
    local function start(cmd)
      argv = cmd
      return true
    end
    H.with_patched(run, "run_detached", start, function()
      H.with_patched(windows, "start", start, function()
        H.with_patched(run_argv, "run_blocking_captured", function(cmd)
          converted = cmd
          return false, ""
        end, function()
          -- no PowerShell: the plain call of the file manager
          H.with_patched(executable, "installed", function()
            return false
          end, function()
            H.with_patched(vim.fn, "executable", function(name)
              return (name == "xdg-open" or name == "nautilus") and 1 or 0
            end, body)
          end)
        end)
      end)
    end)
  end)

  vim.uv.chdir(cwd)
  vim.env.LIB_REVEAL = nil
  for module, value in pairs(saved) do
    package.loaded[module] = value or nil
  end
  vim.fn.delete(dir, "rf")
  if not passed then
    error(err, 0)
  end
end
