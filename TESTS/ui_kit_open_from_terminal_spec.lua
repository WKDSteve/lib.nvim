-- TESTS/ui_kit_open_from_terminal_spec.lua -- a prompt opened by a Terminal-mode mapping is typed into at once.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  for _, case in ipairs({
    { "input", "abc<CR>", "abc" },
    { "live_input", "abc<CR>", "abc" },
    { "form", "abc<CR>dive<CR>", "abc,dive" },
    { "sheet", "abc<CR>dive<CR>", "abc,dive" },
    { "picker", "abc" },
    { "compare", "abc" },
  }) do
    local component, keys, answer = case[1], case[2], case[3]
    typed.with(function(child)
      -- nvim_open_term: a terminal buffer without a process behind it
      child.lua(
        [[local component = ...
          vim.api.nvim_open_term(0, {})
          vim.keymap.set("t", "<F2>", function()
            kit[component]({
              items = { "abc" },
              render = function() end,
              fields = { { name = "a" }, { name = "b" } },
              on_submit = function(v) got[1] = type(v) == "table" and v.a .. "," .. v.b or v end,
            })
          end)]],
        component
      )
      child.type("i")
      eq(child.mode().mode, "t", "in the terminal")
      child.type("<F2>")
      local inserting = child.wait("vim.api.nvim_get_mode().mode == 'i'")
      eq(inserting, true, component .. ": Insert mode is on")
      child.type(keys)
      if answer then
        eq(child.wait("got[1]"), answer, component .. ": the text")
      else
        eq(child.lua("return vim.api.nvim_get_current_line()"), keys, component .. ": the query")
      end
    end)
  end
end
