-- TESTS/to_absolute_spec.lua — lib.nvim.cross.fs.to_absolute
--
-- The contract this exists for: a path made up of nothing but separator
-- characters ("//", "\\\\", "\\/\\", any length or mix) must resolve to
-- exactly the same absolute path as a single separator -- the filesystem
-- root, never the cwd. A naive trailing-separator strip collapses such a
-- string to "" first (which fnamemodify resolves to the cwd, not the
-- root), and on POSIX a literal "\" is just an ordinary filename
-- character, so an un-collapsed backslash-heavy input resolves relative to
-- the cwd rather than to the root either way. Ported from the regression
-- gitsuite.nvim's own dashboard/repos.lua hit (its local, pre-lib.nvim
-- version of this same idea) -- centralized here so every consumer shares
-- one tested implementation instead of re-deriving it.

return function(H)
  local eq, ok = H.eq, H.ok

  local to_absolute = require("lib.nvim.cross.fs.to_absolute")

  eq(type(to_absolute), "function", "to_absolute: module is a function")

  -- --------------------------------------------------------- separator-only

  local root = to_absolute("/")
  local cwd = to_absolute(vim.fn.getcwd())

  ok(root ~= cwd, "to_absolute: a bare '/' must not resolve to the cwd")

  for _, variant in ipairs({ "//", "///", "\\\\", "\\/\\" }) do
    eq(
      to_absolute(variant),
      root,
      ("%q must resolve exactly like a single separator"):format(variant)
    )
    ok(to_absolute(variant) ~= cwd, ("%q must not silently resolve to the cwd"):format(variant))
  end

  -- ------------------------------------------------------- mixed separators

  -- A path spelled with backslashes must resolve to the same absolute path
  -- as its forward-slash spelling, regardless of host OS -- the point
  -- of unifying separators before, not after, fnamemodify ever sees them.
  local tmp = vim.fn.fnamemodify(vim.fn.tempname(), ":h")
  local fwd = to_absolute(tmp .. "/some/nested/dir")
  local back = to_absolute((tmp .. "/some/nested/dir"):gsub("/", "\\"))
  eq(back, fwd, "to_absolute: backslash spelling resolves the same as forward-slash spelling")

  -- --------------------------------------------------------------- ordinary

  ok(
    to_absolute("~"):match("^%a?:?[/\\]") ~= nil or to_absolute("~"):sub(1, 1) == "/",
    "to_absolute: '~' expands to an absolute path"
  )
  eq(
    to_absolute("/foo/bar/"),
    to_absolute("/foo/bar"),
    "to_absolute: a trailing separator is dropped"
  )
  eq(
    to_absolute("/foo//bar"),
    to_absolute("/foo/bar"),
    "to_absolute: an internal separator run collapses"
  )

  -- ------------------------------------------------------- the cwd by a name

  -- "." collapses to nothing; that is the cwd, not the root.
  local here = vim.fs.normalize(vim.fn.getcwd())
  for _, name in ipairs({ ".", "./", "", "a/.." }) do
    for _, opts in ipairs({ {}, { literal = true } }) do
      eq(to_absolute(name, opts), here, ("%q is the cwd"):format(name))
    end
  end

  -- -------------------------------------------------- the home folder, then dots

  local home = vim.fs.normalize(vim.uv.os_homedir())
  local parent = vim.fs.dirname(home)
  for _, opts in ipairs({ {}, { literal = true } }) do
    eq(to_absolute("~", opts), home, "the home folder")
    eq(to_absolute("~/", opts), home, "with a slash")
    eq(to_absolute("~/x/..", opts), home, "back up to it")
    eq(to_absolute("~/..", opts), parent, "and its parent")
    eq(to_absolute("~\\..\\x", opts), to_absolute(parent .. "/x"), "the other slash")
    eq(to_absolute("./~/x", opts), here .. "/~/x", "a folder named ~ is a name")
    eq(to_absolute("a/../~", opts), here .. "/~", "also behind dots")
  end
  vim.env.LIB_TO_ABSOLUTE = home
  eq(to_absolute("$LIB_TO_ABSOLUTE/.."), parent, "the parent of what a variable names")
  eq(
    to_absolute("$LIB_TO_ABSOLUTE/..", { literal = true }),
    here,
    "a name that looks like a variable is a name"
  )
  vim.env.LIB_TO_ABSOLUTE = "~/x"
  eq(to_absolute("$LIB_TO_ABSOLUTE/y"), home .. "/x/y", "a variable whose value begins with ~")
  eq(to_absolute("$LIB_TO_ABSOLUTE/../.."), parent, "and dots behind it")
  vim.env.LIB_TO_ABSOLUTE = nil

  -- ------------------------------------------------------ the root of a drive

  if vim.fn.has("win32") == 0 then
    eq(root, "/", "the root")
    eq(to_absolute("C:/"), here .. "/C:", "a folder named like a drive is a name here")
    return
  end

  local drive = here:sub(1, 2)
  ok(#here > 3, "the cwd of this spec is not the root of its drive")
  for _, opts in ipairs({ {}, { literal = true } }) do
    for _, spelling in ipairs({ "/", "\\", "//", "/.", "/..", "\\Windows\\.." }) do
      local path = drive .. spelling
      eq(to_absolute(path, opts), drive .. "/", ("%q is the root of the drive"):format(path))
      ok(vim.uv.fs_stat(to_absolute(path, opts)).ino ~= vim.uv.fs_stat(here).ino, path)
    end
    eq(to_absolute("/", opts), drive .. "/", "the root of the current drive")
    eq(to_absolute(drive, opts), here, "a drive alone is its current folder")
    eq(to_absolute(drive .. "x", opts), here .. "/x", "and a name behind it lies in there")
    eq(to_absolute(drive .. "/x/", opts), drive .. "/x", "below the root no slash is left")
    eq(to_absolute(drive .. "/x/..", opts), drive .. "/", "back up to the root")
    eq(to_absolute("//nas/share/", opts), "//nas/share", "a share")
    eq(to_absolute("\\\\nas\\share\\a\\..\\..", opts), "//nas/share", "never above the share")
    -- a device path names the drive (its root) with the slash and the volume itself without
    eq(to_absolute("\\\\?\\" .. drive, opts), "//?/" .. drive, "the volume")
    ok(
      vim.list_contains(
        { drive .. "/", "//?/" .. drive .. "/" },
        to_absolute("\\\\?\\" .. drive .. "\\", opts)
      ),
      "the root by a device path"
    )
  end
end
