-- TESTS/fs_literal_spec.lua -- lib.nvim.fs.literal and the `literal` option of to_absolute and
-- normalize_path: `$NAME` in the name of something on disk is no variable. What a user typed is
-- still expanded without the option.

return function(H)
  local eq = H.eq
  local literal = require("lib.nvim.fs.literal")
  local to_absolute = require("lib.nvim.cross.fs.to_absolute")
  local normalize_path = require("lib.nvim.normalize.utils").normalize_path

  local cwd = vim.fs.normalize(vim.fn.getcwd(), { expand_env = false })
  vim.env.LIB_LITERAL_SPEC = "val"
  local passed, err = pcall(H.with_patched, vim.uv, "os_homedir", function()
    return "/home/spec"
  end, function()
    eq(literal.normalize("a/./$LIB_LITERAL_SPEC.md"), "a/$LIB_LITERAL_SPEC.md", "normalize: $")
    eq(literal.normalize("~$LIB_LITERAL_SPEC.md"), "~$LIB_LITERAL_SPEC.md", "normalize: ~$")
    eq(literal.normalize("~/x"), "~/x", "normalize: a folder called ~")
    eq(literal.home("~/x"), "/home/spec/x", "home: ~/")
    eq(literal.home("~"), "/home/spec", "home: ~ alone")
    eq(literal.home("~x"), "~x", "home: ~x is a name")

    local function absolute(path)
      return literal.normalize(literal.absolute(path))
    end
    eq(absolute("~/$LIB_LITERAL_SPEC.md"), "/home/spec/$LIB_LITERAL_SPEC.md", "absolute: only ~/")
    eq(
      absolute("~$LIB_LITERAL_SPEC.md"),
      cwd .. "/~$LIB_LITERAL_SPEC.md",
      "absolute: ~$ in the cwd"
    )

    local real = { literal = true }
    eq(to_absolute("$LIB_LITERAL_SPEC.md", real), cwd .. "/$LIB_LITERAL_SPEC.md", "to_absolute")
    eq(to_absolute("$LIB_LITERAL_SPEC.md"), cwd .. "/val.md", "to_absolute: typed, expanded")
    eq(normalize_path("a/$LIB_LITERAL_SPEC.md", real), "a/$LIB_LITERAL_SPEC.md", "normalize_path")
    eq(normalize_path("~/$LIB_LITERAL_SPEC", real), "/home/spec/$LIB_LITERAL_SPEC", "... with ~/")
    eq(normalize_path("a/$LIB_LITERAL_SPEC.md"), "a/val.md", "normalize_path: typed, expanded")
  end)
  vim.env.LIB_LITERAL_SPEC = nil
  if not passed then
    error(err, 0)
  end
end
