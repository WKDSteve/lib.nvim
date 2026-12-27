-- TESTS/selection_linewise_spec.lua -- buf_win_tab.selection gives whole lines while linewise Visual
-- mode is still active, wherever the cursor stands in them.

return function(H)
  local eq = H.eq
  local api = vim.api
  local selection = require("lib.nvim.buf_win_tab.selection")

  local before = api.nvim_get_current_buf()
  local buf = api.nvim_create_buf(true, true)
  api.nvim_set_current_buf(buf)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "first line", "second line" })

  api.nvim_win_set_cursor(0, { 1, 4 })
  vim.cmd("normal! V")
  local one = selection.get_visual_selection()
  eq(one.lines[1], "first line", "one line: whole")
  eq(one.start_col, 1, "one line: starts at column 1")
  eq(one.end_col, 10, "one line: ends at the last byte")

  api.nvim_win_set_cursor(0, { 2, 2 })
  local two = selection.get_visual_selection()
  eq(table.concat(two.lines, "|"), "first line|second line", "two lines: whole")
  vim.cmd("normal! \27")

  api.nvim_set_current_buf(before)
  api.nvim_buf_delete(buf, { force = true })
end
