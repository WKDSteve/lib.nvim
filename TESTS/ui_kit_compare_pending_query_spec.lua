-- TESTS/ui_kit_compare_pending_query_spec.lua -- a pick made before the query debounce fired is taken from
-- the list of what is in the prompt, not from the list of the previous keystroke.

return function(H)
  local eq = H.eq
  local api = vim.api
  local compare = require("lib.nvim.ui.kit.compare")

  local marked, second
  local handle = compare.open({
    items = { "apple", "banana", "cherry" },
    render = function(item, surface)
      surface:set_lines({ item })
    end,
    on_compare = function(a, b)
      marked, second = a, b
    end,
  })

  local function type_query(text)
    local buf = handle.slots().prompt.bufnr
    api.nvim_buf_set_lines(buf, 0, -1, false, { text })
    api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  end

  type_query("cher")
  handle.confirm()
  type_query("bana")
  handle.confirm()

  eq(marked, "cherry", "the first pick is the match of the typed query")
  eq(second, "banana", "the second pick too")
  handle.close()
  vim.cmd("stopinsert")
end
