-- TESTS/fs_path_joinpath_spec.lua -- lib.nvim.fs.path.joinpath (and Path:joinpath): a UNC first part keeps both
-- leading slashes, everything else is what `vim.fs.joinpath` gives. Text only, nothing is looked up.

return function(H)
  local eq = H.eq
  local join = require("lib.nvim.fs.path").joinpath
  local Path = require("lib.nvim.fs.path.object")
  local WINDOWS = vim.fn.has("win32") == 1

  eq(join({ "//server/share", "a", "b.txt" }), "//server/share/a/b.txt", "both slashes stay")
  eq(join({ "//server/share" }), "//server/share", "one part alone")
  eq(join({ "//server/share/", "//a" }), "//server/share/a", "a later part adds no slashes")
  eq(Path.new("//server/share"):joinpath("a").path, "//server/share/a", "Path:joinpath")
  eq(
    require("lib.nvim.fs.literal").keep_unc("/server/share", "\\\\server\\share", true),
    "//server/share",
    "backslashes, Windows"
  )
  if WINDOWS then
    eq(join({ "\\\\server\\share", "a" }), "//server/share/a", "backslashes")
  end

  -- as before: nothing is made of what a later part begins with, nor behind an empty first part
  for _, parts in ipairs({
    { "", "a" },
    { "", "//server", "x" },
    { "a", "//server" },
    { "/", "a" },
    { "//", "a" },
    { "///x", "a" },
    { "C:/", "a" },
    { "C:", "a" },
    { "a", "", "b" },
    { "a/", "/b/" },
    { "~", "$x" },
  }) do
    eq(
      join(parts),
      vim.fs.joinpath(unpack(parts)),
      "as joinpath: " .. vim.inspect(parts, { newline = " " })
    )
  end
end
