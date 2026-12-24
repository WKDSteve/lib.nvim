-- TESTS/ui_kit_open_in_write_spec.lua -- a kit dialog opened by a BufWriteCmd has the focus: what is typed answers
-- it and does not go into the file.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  for _, case in ipairs({
    { "input", "new name<CR>", "new name" },
    { "live_input", "new name<CR>", "new name" },
    { "select", "j<CR>", "b" },
    { "confirm", "y", "true" },
    { "prompt", "y", "true" },
  }) do
    local component, keys, answer = case[1], case[2], case[3]
    typed.with(function(child)
      child.lua(
        [[local component = ...
          vim.cmd("file remote")
          vim.bo.buftype = "acwrite"
          vim.api.nvim_buf_set_lines(0, 0, -1, false, { "file text" })
          file = vim.api.nvim_get_current_win()
          local function answered(v) got[1] = tostring(v) end
          vim.api.nvim_create_autocmd("BufWriteCmd", {
            buffer = 0,
            callback = function()
              kit[component]({
                question = "sure?",
                items = { "a", "b" },
                on_submit = answered,
                on_select = answered,
                on_answer = answered,
              })
            end,
          })]],
        component
      )
      child.type(":w<CR>")
      eq(child.wait("vim.api.nvim_get_current_win() ~= file"), true, component .. ": has the focus")
      child.type(keys)
      eq(child.wait("got[1]"), answer, component .. ": the keys answer it")
      eq(
        child.lua(
          "return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(file), 0, -1, false)[1]"
        ),
        "file text",
        component .. ": the file is as it was"
      )
      eq(
        child.lua("return vim.api.nvim_win_get_cursor(file)[2]"),
        0,
        component .. ": its cursor too"
      )
      eq(child.mode().mode, "n", component .. ": Normal mode afterwards")
    end)
  end
end
