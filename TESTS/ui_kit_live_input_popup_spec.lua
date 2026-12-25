-- TESTS/ui_kit_live_input_popup_spec.lua -- live_input reports the query while a completion popup is open.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  dofile(dir .. "/typed_child.lua").with(function(child)
    child.lua([[
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "hello help held" })
      vim.o.completeopt = "menuone,noinsert"
      kit.live_input({ debounce = 10, on_change = function(q) got[#got + 1] = q end })]])
    child.type("h")
    H.eq(child.wait("got[1]"), "h", "on_change got the first letter")
    child.type("<C-n>")
    H.eq(child.wait("vim.fn.pumvisible() == 1"), true, "the popup is open")
    child.type("e")
    H.eq(child.lua("return vim.fn.pumvisible()"), 1, "and stays open while typing")
    H.eq(
      child.wait("got[#got] == 'he'"),
      true,
      "on_change got the letter typed with the popup open"
    )
  end)

  -- ... and so do the lists that filter by a query. Their <C-n> moves the selection: the popup is 'autocomplete'.
  if vim.fn.exists("&autocomplete") == 0 then
    return H.skipped("picker and compare with a popup open", "no 'autocomplete' before Neovim 0.12")
  end
  for _, component in ipairs({ "picker", "compare" }) do
    dofile(dir .. "/typed_child.lua").with(function(child)
      child.lua(
        [[vim.api.nvim_buf_set_lines(0, 0, -1, false, { "hello help held" })
          vim.o.autocomplete = true
          local component = ...
          local handle = kit[component]({
            items = { "hat", "hello" },
            render = function(item, surf) surf:set_lines({ item }) end,
          })
          slots = component == "compare" and handle.slots() or handle.slots
          function results()
            return vim.trim(table.concat(vim.api.nvim_buf_get_lines(slots.results.bufnr, 0, -1, false), "|"))
          end]],
        component
      )
      child.type("h")
      H.eq(child.wait("vim.fn.pumvisible() == 1"), true, component .. ": the popup is open")
      child.type("e")
      H.eq(child.wait("results() == 'hello'"), true, component .. ": the list follows")
    end)
  end
end
