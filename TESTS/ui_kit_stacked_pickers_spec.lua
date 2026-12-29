-- TESTS/ui_kit_stacked_pickers_spec.lua -- kit.pickers opened over each other: each end gives the focus back to the
-- window its list was opened from.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  local open = [[
    vim.o.splitright = true
    vim.cmd("vsplit")
    file = vim.api.nvim_get_current_win()
    prompts = {}
    function open(name)
      kit.picker({
        items = { name .. " row" },
        on_close = function() got[#got + 1] = name end,
      })
      prompts[name] = vim.api.nvim_get_current_win()
    end]]

  for _, keys in ipairs({ "<Esc>", "<C-o>:q<CR>" }) do
    typed.with(function(child)
      child.lua(open)
      for _, name in ipairs({ "first", "second", "third" }) do
        child.lua("open(...)", name)
        eq(child.mode().mode, "i", keys .. ": the " .. name .. " list is there")
      end
      for i, step in ipairs({ { "third", "second" }, { "second", "first" } }) do
        child.type(keys)
        eq(child.wait("got[" .. i .. "]"), step[1], keys .. ": the upper list ends")
        eq(
          child.lua("return vim.api.nvim_get_current_win() == prompts[...]", step[2]),
          true,
          keys .. ": the focus is in the " .. step[2] .. " list"
        )
        if keys == "<Esc>" then
          eq(child.mode().mode, "i", keys .. ": and is typed into")
        else
          child.type("i") -- `:q` ends Insert mode
        end
      end
      child.type(keys)
      eq(child.wait("got[3]"), "first", keys .. ": the last one ends by a key, too")
      eq(
        child.lua("return vim.api.nvim_get_current_win() == file"),
        true,
        keys .. ": back in the window the first was opened from"
      )
      eq(child.mode().mode, "n", keys .. ": in Normal mode")
      eq(child.lua("return #got"), 3, keys .. ": each of them once")
    end)
  end

  -- the user is somewhere else when a list is closed: the focus stays there
  typed.with(function(child)
    child.lua([[
      vim.cmd("vsplit")
      local other = vim.api.nvim_get_current_win()
      vim.cmd("wincmd p")
      handle = kit.picker({ items = { "row" } })
      vim.api.nvim_set_current_win(other)
      handle.close()
      stayed = vim.api.nvim_get_current_win() == other]])
    eq(child.lua("return stayed"), true, "a list without the focus does not move it")
  end)
end
