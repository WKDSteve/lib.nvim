-- TESTS/ui_kit_picker_pending_submit_spec.lua -- the caller-filled picker delivers a pending query before it
-- submits, as item mode does: the submitted row belongs to what is in the prompt.

return function(H)
  local eq = H.eq
  local api = vim.api
  local picker = require("lib.nvim.ui.kit.picker")

  local submitted, handle
  handle = picker.open({
    on_change = function(query)
      handle.set_results({ "result for " .. query })
    end,
    on_submit = function(_, text)
      submitted = text
    end,
  })
  handle.set_results({ "stale" })

  local buf = handle.slots.prompt.bufnr
  api.nvim_buf_set_lines(buf, 0, -1, false, { "abc" })
  api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  handle.submit()

  eq(submitted, "result for abc", "submit sees the results of the typed query")
  vim.cmd("stopinsert")
end
