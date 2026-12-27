-- TESTS/insert_lines_spec.lua -- inserting at the end of a buffer leaves the cursor inside it.

return function(H)
  local eq = H.eq
  local api = vim.api
  local insert_lines = require("lib.nvim.buffer.insert_lines")

  local before = api.nvim_get_current_buf()
  local buf = api.nvim_create_buf(true, true)
  api.nvim_set_current_buf(buf)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "b" })

  local ok, err = pcall(insert_lines, { "c", "d" }, { position = "end" })
  eq(ok, true, "insert at the end does not raise: " .. tostring(err))
  eq(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "|"), "a|b|c|d", "lines appended")
  eq(api.nvim_win_get_cursor(0)[1], 4, "cursor on the last line")

  api.nvim_set_current_buf(before)
  api.nvim_buf_delete(buf, { force = true })
end
