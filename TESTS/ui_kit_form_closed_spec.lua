-- TESTS/ui_kit_form_closed_spec.lua -- closing the window of an optional field aborts a kit.form; <Esc> skips the field.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  for _, case in ipairs({
    { "<C-o>:q<CR>", "cancelled" },
    { "<C-o>:tabclose<CR>", "cancelled" },
    { "<Esc>last<CR>", "one,,last" },
  }) do
    for _, back in ipairs({ false, true }) do
      dofile(dir .. "/typed_child.lua").with(function(child)
        child.lua(
          [[vim.cmd("tabnew")
            kit.form({
              back = ...,
              fields = { { name = "a", required = true }, { name = "b" }, { name = "c" } },
              on_submit = function(v) got[#got + 1] = table.concat({ v.a, v.b, v.c }, ",") end,
              on_cancel = function() got[#got + 1] = "cancelled" end,
            })
            function floats()
              return #vim.tbl_filter(function(win)
                return vim.api.nvim_win_get_config(win).relative ~= ""
              end, vim.api.nvim_list_wins())
            end]],
          back
        )
        child.type("one<CR>")
        child.type(case[1])
        local what = case[1] .. (back and " with back" or "")
        H.eq(child.wait("got[1]"), case[2], what)
        H.eq(child.lua("return #got"), 1, what .. ": one answer")
        H.eq(child.lua("return floats()"), 0, what .. ": no further field")
        H.eq(child.mode().mode, "n", what .. ": Normal mode")
      end)
    end
  end
end
