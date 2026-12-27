-- TESTS/selection_multibyte_spec.lua -- buf_win_tab.selection keeps the last character of a selection
-- whole when it takes several bytes.

return function(H)
  local eq = H.eq
  local api = vim.api
  local selection = require("lib.nvim.buf_win_tab.selection")

  local before = api.nvim_get_current_buf()
  local buf = api.nvim_create_buf(true, true)
  api.nvim_set_current_buf(buf)
  local umlaut = vim.fn.nr2char(0xE4)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "a" .. umlaut .. "b", "x" .. umlaut })

  api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd("normal! v")
  api.nvim_win_set_cursor(0, { 1, 1 })
  local live = selection.get_visual_selection()
  eq(live.lines[1], "a" .. umlaut, "live: the last character is whole")
  eq(live.end_col, 3, "live: end_col is its last byte")
  vim.cmd("normal! \27")

  local ended = selection.get_visual_selection()
  eq(ended.lines[1], "a" .. umlaut, "after Visual mode: the last character is whole")

  api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd("normal! v")
  api.nvim_win_set_cursor(0, { 2, 1 })
  local two = selection.get_visual_selection()
  eq(two.lines[2], "x" .. umlaut, "several lines: the last character is whole")
  vim.cmd("normal! \27")

  api.nvim_set_current_buf(before)
  api.nvim_buf_delete(buf, { force = true })
end
