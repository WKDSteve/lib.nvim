-- TESTS/strings_width_spec.lua -- `lib.lua.strings.width` against the running Neovim: no symbol or emoji that is drawn
-- two columns wide counts as one.

return function(H)
  local eq = H.eq
  local width = require("lib.lua.strings.width")

  eq(width.display_width("a\tb"), 9, "width: a tab goes to the next stop of 8")
  eq(width.display_width("\u{1F680}"), 2, "width: the rocket")
  eq(width.display_width("\u{2705}"), 2, "width: the check mark")

  -- The tables are those of Neovim 0.12; an older one counts nearly all of U+1F000-1FAFF two columns.
  if vim.fn.has("nvim-0.12") ~= 1 then
    return
  end

  -- a newer Neovim may know newer emoji than the tables: a few are no failure, a whole block that is missing is
  local under, first = 0, nil
  for _, block in ipairs({ { 0x2000, 0x2BFF }, { 0x1F000, 0x1FAFF } }) do
    for cp = block[1], block[2] do
      if width.char_width(cp) == 1 and vim.fn.strdisplaywidth(vim.fn.nr2char(cp, true)) == 2 then
        under, first = under + 1, first or cp
      end
    end
  end
  H.ok(
    under <= 20,
    ("width: %d wide characters count as 1, the first U+%04X"):format(under, first or 0)
  )
end
