-- TESTS/ui_kit_picker_close_mode_spec.lua -- the mode a closing kit.picker / kit.compare leaves behind.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  local open = [[local component, chain = ...
    file = vim.api.nvim_get_current_win()
    local function next_prompt()
      got[#got + 1] = "closed"
      if chain then
        kit.input({ on_submit = function(v) got[#got + 1] = v end })
      end
    end
    handle = kit[component]({
      items = { "abc", "abd" },
      render = function(item, surf) surf:set_lines({ item }) end,
      on_submit = component == "picker" and next_prompt or nil,
      on_close = component == "compare" and next_prompt or nil,
    })]]

  -- the callback opens the next prompt: it is typed into at once
  for component, keys in pairs({ picker = "a<CR>", compare = "a<Esc>" }) do
    typed.with(function(child)
      child.lua(open, component, true)
      child.type(keys)
      eq(child.mode().mode, "i", component .. ": the next prompt is in Insert mode")
      child.type("dive<CR>")
      eq(child.wait("got[2]"), "dive", component .. ": what is typed is text")
      eq(child.mode().mode, "n", component .. ": Normal mode after the last one")
    end)
  end

  -- without a next prompt Insert mode does not go on in the user's window
  for _, component in ipairs({ "picker", "compare" }) do
    for _, keys in ipairs({ "a<Esc>", "a<C-o>:q<CR>", "a<C-o>:bwipeout!<CR>" }) do
      typed.with(function(child)
        child.lua(open, component, false)
        child.type(keys)
        eq(child.lua("return vim.api.nvim_get_current_win() == file"), true, component .. keys)
        eq(child.mode().mode, "n", component .. " " .. keys .. ": Normal mode")
      end)
    end

    -- closed from elsewhere while the user types in the file
    typed.with(function(child)
      child.lua(open .. " vim.api.nvim_set_current_win(file)", component, false)
      child.type("<Esc>itext")
      child.lua("handle.close()")
      child.type("dd")
      eq(child.lua("return vim.api.nvim_get_current_line()"), "textdd", component .. ": still text")
    end)
  end
end
