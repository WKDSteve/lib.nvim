-- TESTS/context_current_handle_spec.lua -- `get(0)` of the two context modules means "the current
-- one", not a cache entry of its own that outlives a switch of buffer or window.

return function(H)
  local eq = H.eq
  local api = vim.api
  local buffer_ctx = require("lib.nvim.buffer.context")
  local window_ctx = require("lib.nvim.window.context")

  local first = api.nvim_create_buf(true, true)
  local second = api.nvim_create_buf(true, true)
  api.nvim_buf_set_lines(first, 0, -1, false, { "one" })
  api.nvim_buf_set_lines(second, 0, -1, false, { "one", "two" })
  eq(
    api.nvim_buf_get_changedtick(first),
    api.nvim_buf_get_changedtick(second),
    "fixture: both buffers have the same changedtick"
  )

  local before = api.nvim_get_current_buf()
  api.nvim_set_current_buf(first)
  eq(buffer_ctx.get(0).bufnr, first, "buffer: get(0) names the current buffer")
  api.nvim_set_current_buf(second)
  eq(buffer_ctx.get(0).bufnr, second, "buffer: get(0) after a switch")
  eq(buffer_ctx.get(0).line_count, 2, "buffer: its own line count")

  window_ctx.clear_cache()
  local w1 = api.nvim_get_current_win()
  eq(window_ctx.get(0).winid, w1, "window: get(0) names the current window")
  vim.cmd("split")
  local w2 = api.nvim_get_current_win()
  eq(window_ctx.get(0).winid, w2, "window: get(0) after a switch")
  window_ctx.invalidate(0)
  local misses = window_ctx.get_stats().misses
  window_ctx.get(w2)
  eq(window_ctx.get_stats().misses, misses + 1, "window: invalidate(0) drops the current one")

  api.nvim_win_close(w2, true)
  window_ctx.clear_cache()
  api.nvim_set_current_buf(before)
  api.nvim_buf_delete(first, { force = true })
  api.nvim_buf_delete(second, { force = true })
end
