-- TESTS/ui_kit_newline_label_spec.lua -- a newline in an item's text (a file name may have one) is drawn as a space.
-- The buffer refuses it: opening raised an error, and kit.shortlist and kit.compare left windows behind.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  for _, component in ipairs({ "shortlist", "compare", "menu", "toast" }) do
    dofile(dir .. "/typed_child.lua").with(function(child)
      child.lua(
        [[local component = ...
          opened, err = pcall(kit[component], {
            items = component == "menu" and { { name = "one\ntwo", rtxt = "a\nb" } } or { "one\ntwo" },
            message = { "one\ntwo" },
            render = function(_, surf) surf:set_lines({ "preview" }) end,
          })
          function shown()
            for _, win in ipairs(vim.api.nvim_list_wins()) do
              local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
              if table.concat(lines, "|"):find("one two", 1, true) then
                return true
              end
            end
            return false
          end]],
        component
      )
      H.eq(child.lua("return opened or err"), true, component .. ": opens")
      H.eq(child.wait("shown()"), true, component .. ": one row, the newline is a space")
    end)
  end
end
