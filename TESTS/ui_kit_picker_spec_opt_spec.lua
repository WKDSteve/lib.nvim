-- TESTS/ui_kit_picker_spec_opt_spec.lua -- kit.picker mounts a caller's own arrangement (`opts.spec`): a list
-- without a preview keeps its prompt wiring, and a resize lays it out by that spec again.

return function(H)
  local eq = H.eq
  local api = vim.api
  local picker = require("lib.nvim.ui.kit.picker")

  local spec = {
    width = 0.5,
    height = 0.5,
    rows = { { name = "prompt", height = 3 }, { name = "results" } },
  }
  local seen
  local handle = picker.open({
    spec = spec,
    debounce = 0,
    on_change = function(query)
      seen = query
    end,
  })
  H.ok(handle, "the picker opens")
  eq(handle.slots.preview, nil, "no preview slot is mounted")
  H.ok(handle.slots.prompt and handle.slots.results, "prompt and results are")

  local results = handle.slots.results
  local columns = vim.o.columns
  eq(
    api.nvim_win_get_width(results.winid),
    math.floor(columns * 0.5) - 2,
    "the list has the width of the spec"
  )
  eq(
    api.nvim_win_get_width(handle.slots.prompt.winid),
    api.nvim_win_get_width(results.winid),
    "the prompt is as wide as the list"
  )

  -- the prompt still drives on_change
  api.nvim_buf_set_lines(handle.slots.prompt.bufnr, 0, -1, false, { "abc" })
  api.nvim_exec_autocmds("TextChanged", { buffer = handle.slots.prompt.bufnr })
  vim.wait(200, function()
    return seen ~= nil
  end)
  eq(seen, "abc")

  -- a resize is laid out by the same spec
  local before = vim.o.columns
  vim.o.columns = before - 20
  api.nvim_exec_autocmds("VimResized", {})
  eq(
    api.nvim_win_get_width(results.winid),
    math.floor(vim.o.columns * 0.5) - 2,
    "after a resize the list follows the spec"
  )
  vim.o.columns = before

  handle.close()
  eq(results:is_valid(), false, "closing closes the list")

  -- a spec without a results slot cannot be a picker
  local none = picker.open({ spec = { rows = { { name = "prompt", height = 3 } } } })
  eq(none, nil, "a spec without the results slot opens nothing")
  vim.cmd("stopinsert")
end
