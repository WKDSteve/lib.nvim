-- TESTS/ui_kit_open_from_terminal_spec.lua -- a prompt opened by a Terminal-mode mapping is typed into at once.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  for _, component in ipairs({ "input", "live_input", "form" }) do
    typed.with(function(child)
      -- nvim_open_term: a terminal buffer without a process behind it
      child.lua(
        [[local component = ...
          vim.api.nvim_open_term(0, {})
          vim.keymap.set("t", "<F2>", function()
            kit[component]({
              fields = { { name = "a" }, { name = "b" } },
              on_submit = function(v) got[1] = type(v) == "table" and v.a .. "," .. v.b or v end,
            })
          end)]],
        component
      )
      child.type("i")
      eq(child.mode().mode, "t", "in the terminal")
      child.type("<F2>")
      eq(
        child.wait("vim.api.nvim_get_mode().mode == 'i'"),
        true,
        component .. ": Insert mode is on"
      )
      child.type(component == "form" and "abc<CR>dive<CR>" or "abc<CR>")
      eq(
        child.wait("got[1]"),
        component == "form" and "abc,dive" or "abc",
        component .. ": the text"
      )
    end)
  end
end
