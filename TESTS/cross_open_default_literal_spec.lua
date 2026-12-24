-- TESTS/cross_open_default_literal_spec.lua -- cross.open_default with `literal = true`: the name of
-- a file is handed over as it is, `$NAME` and all, and never taken for a URL. Nothing is started.

return function(H)
  local eq = H.eq
  local open_default = require("lib.nvim.cross.open_default")

  local modules = { is_windows = false, is_wsl = false, is_macos = false }
  local saved = {}
  for name, value in pairs(modules) do
    local module = "lib.nvim.cross.platform." .. name
    saved[module] = package.loaded[module] or false
    package.loaded[module] = function()
      return value
    end
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  dir = assert(vim.uv.fs_realpath(dir)):gsub("\\", "/")
  for _, name in ipairs({ "$LIB_OPEN_SPEC.md", "val.md", "www.notes.md" }) do
    vim.fn.writefile({ name }, dir .. "/" .. name)
  end

  local opened
  local cwd = vim.uv.cwd()
  vim.env.LIB_OPEN_SPEC = "val"
  vim.uv.chdir(dir)
  local passed, err = pcall(
    H.with_patched,
    require("lib.nvim.cross.run"),
    "run_detached",
    function(argv)
      opened = argv
      return true
    end,
    function()
      H.with_patched(vim.fn, "executable", function()
        return 1
      end, function()
        local real = { literal = true }
        eq(open_default("$LIB_OPEN_SPEC.md", real), true, "a file called $NAME opens")
        eq(opened[2], dir .. "/$LIB_OPEN_SPEC.md", "under its own name")
        eq(open_default("www.notes.md", real), true, "a file that looks like a URL opens")
        eq(opened[2], dir .. "/www.notes.md", "as a file")
        eq(
          open_default("www.notes.md", { literal = true, schemes = {} }),
          true,
          "no scheme to judge"
        )

        opened = nil
        vim.fn.delete(dir .. "/$LIB_OPEN_SPEC.md")
        local ok_gone, why = open_default(dir .. "/$LIB_OPEN_SPEC.md", real)
        eq(ok_gone, false, "a missing file is an error")
        eq(why, "no such file or directory: " .. dir .. "/$LIB_OPEN_SPEC.md", "that names it")
        eq(opened, nil, "and the file the variable names is not opened instead")

        -- typed, without the option: expanded as ever
        eq(open_default(dir .. "/$LIB_OPEN_SPEC.md"), true, "without the option")
        eq(opened[2], dir .. "/val.md", "a variable is a variable")
      end)
    end
  )
  vim.uv.chdir(cwd)
  vim.env.LIB_OPEN_SPEC = nil
  for module, value in pairs(saved) do
    package.loaded[module] = value or nil
  end
  vim.fn.delete(dir, "rf")
  if not passed then
    error(err, 0)
  end
end
