-- TESTS/markdown_table_indent_spec.lua -- lib.nvim.markdown.table keeps the indentation of a table in a list.

return function(H)
  local eq = H.eq
  local T = require("lib.nvim.markdown.table")

  local src = { "- item", "", "  | a | b |", "  |---|---|", "  | long | 1 |" }
  local out = T.format_lines(src)
  eq(
    table.concat(out, "\n"),
    "- item\n\n  | a    | b |\n  |------|---|\n  | long | 1 |",
    "format_lines: the table stays inside the list item"
  )
  eq(
    table.concat(T.format_lines(out), "\n"),
    table.concat(out, "\n"),
    "a second run changes nothing"
  )
end
