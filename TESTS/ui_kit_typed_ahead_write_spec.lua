-- TESTS/ui_kit_typed_ahead_write_spec.lua -- keys typed ahead of a dialog that a BufWriteCmd opens: they do not
-- change the file and do not answer a question; a prompt that is typed into gets them.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  for _, case in ipairs({
    { "confirm", "ddy<CR>" },
    { "ask", "ddy<CR>" },
    { "prompt", "ddy<CR>" },
    { "select", "ddj<CR>" },
    { "input", "dd <Left><Left>new<CR>", "dnewd " },
    { "live_input", "new name<CR>", "new name" },
  }) do
    local component, ahead, answer = case[1], case[2], case[3]
    typed.with(function(child)
      child.lua(
        [[local component = ...
          vim.cmd("file remote")
          vim.bo.buftype = "acwrite"
          vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two" })
          file = vim.api.nvim_get_current_win()
          local function answered(v) got[#got + 1] = tostring(v) end
          vim.api.nvim_create_autocmd("BufWriteCmd", {
            buffer = 0,
            callback = function()
              opened = true
              kit[component]({
                question = "Overwrite?",
                items = { "a", "b" },
                on_submit = answered,
                on_select = answered,
                on_answer = answered,
                on_cancel = function() answered("cancelled") end,
              })
            end,
          })]],
        component
      )
      child.type(":w<CR>" .. ahead)
      child.wait("opened")
      if answer then
        eq(child.wait("got[1]"), answer, component .. ": the prompt got what was typed for it")
      else
        eq(child.wait("vim.api.nvim_get_current_win() ~= file"), true, component .. ": is open")
        eq(child.lua("return #got"), 0, component .. ": nothing has answered it")
        child.type("<Esc>")
        eq(child.wait("got[1]") ~= nil, true, component .. ": it takes keys now")
      end
      eq(
        child.lua([[local buf = vim.api.nvim_win_get_buf(file)
          return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "|")]]),
        "one|two",
        component .. ": the file is as it was"
      )
    end)
  end
end
