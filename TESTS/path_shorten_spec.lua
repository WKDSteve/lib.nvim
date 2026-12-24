-- TESTS/path_shorten_spec.lua -- lib.nvim.fs.path_shorten, style "fit": within the width at every width, and never
-- cut inside a character.

return function(H)
  local eq, ok = H.eq, H.ok
  local shorten = require("lib.nvim.fs.path_shorten")
  local sep = package.config:sub(1, 1)
  local function native(path)
    return (path:gsub("/", sep))
  end

  for _, path in ipairs({
    "/home/me/projekte/übergrößen/äöü.txt",
    "/a/ünïcödé-ñame-😀😀😀-日本語.md",
    "äöüäöüäöü",
    "/////////",
    "/home/me/plain/ascii/file.lua",
  }) do
    path = native(path)
    for width = 1, #path + 1 do
      for _, ell in ipairs({ "…", ".." }) do
        local out = shorten(path, width, { ellipsis = ell })
        local where = ("%q at %d: %q"):format(path, width, out)
        ok(vim.str_utfindex(out, "utf-32") and vim.fn.strtrans(out) == out, "whole: " .. where)
        ok(#out <= width or out == ell, "within the width: " .. where)
      end
    end
  end

  eq(
    shorten(native("/x/äöü.txt"), 9),
    "…ü.txt",
    "the character that fits only in part is left out"
  )
  eq(shorten(native("/x/file.lua"), 7), "….lua", "ascii: as many characters as fit")
  -- a name that is not UTF-8 keeps what fits
  local latin = ("\164"):rep(20)
  ok(#shorten(latin, 13) >= 3 + 7, "bytes that are no characters are not eaten up")
end
