-- TESTS/ui_kit_compare_focus_spec.lua -- kit.compare gives the focus back to the window it was opened from.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  -- three windows, opened from the one in the middle
  local setup = [[
    vim.cmd("vsplit | vsplit | wincmd =")
    wins = vim.api.nvim_tabpage_list_wins(0)
    from = wins[2]
    vim.api.nvim_set_current_win(from)
    function current()
      local w = vim.api.nvim_get_current_win()
      for i, win in ipairs(wins) do if w == win then return i end end
      return "a float"
    end
    handle = kit.compare({
      items = { "abc", "abd" },
      render = function(item, surf) surf:set_lines({ item }) end,
      on_close = function(a, b) got = { a or "none", b or "none", current() } end,
    })]]

  for _, case in ipairs({
    { "<Esc>", "none none" },
    { "ab<Esc>", "none none" },
    { "<C-o>:q<CR>", "none none" },
    { "<CR><Esc>", "abc none", "with one item marked" },
    { "<CR><C-n><CR>q", "abc abd", "from the two panes" },
  }) do
    typed.with(function(child)
      child.lua(setup)
      child.type(case[1])
      local what = case[1] .. " " .. (case[3] or "")
      eq(child.wait("got and got[1] .. ' ' .. got[2]"), case[2], what)
      eq(child.lua("return got[3]"), 2, what .. ": on_close runs in the window it was opened from")
      eq(child.lua("return current()"), 2, what .. ": which has the focus")
    end)
  end

  typed.with(function(child)
    child.lua(setup)
    child.lua("handle.close()")
    eq(child.lua("return current()"), 2, "handle.close(): back in the window it was opened from")
  end)

  -- gone by then: the choice is Neovim's
  typed.with(function(child)
    child.lua(setup)
    child.lua("vim.api.nvim_win_close(from, true)")
    child.type("<Esc>")
    eq(child.wait("got ~= nil"), true, "closed")
    eq(
      child.lua("return current() == 1 or current() == 3"),
      true,
      "one of the windows that are left"
    )
    eq(child.lua("return notified == nil"), true, "without a message")
  end)

  -- the user went elsewhere: the focus stays there
  typed.with(function(child)
    child.lua(setup)
    child.lua("vim.api.nvim_set_current_win(wins[3]); handle.close()")
    eq(child.lua("return current()"), 3, "closed from elsewhere: the focus is not taken away")
  end)
end
