-- TESTS/apply_edits_order_spec.lua -- edits that start at the same place come out in the order they
-- were given (the LSP rule for several inserts at one position).

return function(H)
  local eq = H.eq
  local api = vim.api
  local apply_edits = require("lib.nvim.buffer.apply_edits")

  local buf = api.nvim_create_buf(false, true)
  local function at(col, text, end_col)
    return { start_row = 0, start_col = col, end_row = 0, end_col = end_col or col, text = text }
  end
  local function run(line, edits)
    api.nvim_buf_set_lines(buf, 0, -1, false, { line })
    local result = apply_edits(buf, edits)
    eq(#result.skipped, 0, "nothing skipped")
    return api.nvim_buf_get_lines(buf, 0, -1, false)[1]
  end

  eq(run("xy", { at(1, "A"), at(1, "B") }), "xABy", "two inserts keep their order")

  local many = {}
  for i = 1, 20 do
    many[i] = at(0, string.char(64 + i))
  end
  eq(run("", many), "ABCDEFGHIJKLMNOPQRST", "twenty inserts keep their order")

  eq(run("abc", { at(0, "A"), at(0, "Z", 1) }), "AZbc", "an insert before a replace at its start")
  eq(run("abc", { at(0, "Z", 1), at(0, "A") }), "AZbc", "also when it is given after the replace")

  api.nvim_buf_delete(buf, { force = true })
end
