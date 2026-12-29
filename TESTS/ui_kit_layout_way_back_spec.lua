-- TESTS/ui_kit_layout_way_back_spec.lua -- groups of `ui.kit.layout` opened over each other: closing one gives the
-- focus to the nearest window it was opened from that is still there, also when its opener has closed before it.

return function(H)
  local eq = H.eq
  local api = vim.api
  local layout = require("lib.nvim.ui.kit.layout")
  local ROWS = { rows = { { name = "top", height = 3 }, { name = "list" } } }

  local open = {}
  local function mount()
    local group = layout.mount(ROWS, { enter = "list" })
    open[#open + 1] = group
    return group, group.slots.list.winid
  end

  vim.cmd("tabnew")
  local tab = api.nvim_get_current_tabpage()
  local fine, err = pcall(function()
    -- Neovim would send the focus to `other`, the window before
    vim.cmd("vsplit")
    vim.cmd("vsplit")
    local wins = api.nvim_tabpage_list_wins(tab)
    local file, other = wins[2], wins[3]
    local function start()
      api.nvim_set_current_win(other)
      api.nvim_set_current_win(file)
    end

    start()
    local lower = mount()
    local upper = mount()
    lower.close()
    upper.close()
    eq(
      api.nvim_get_current_win(),
      file,
      "the opener has closed: the window that one was opened from"
    )

    start()
    local lowest, lowest_list = mount()
    local middle = mount()
    upper = mount()
    middle.close()
    upper.close()
    eq(api.nvim_get_current_win(), lowest_list, "the middle one has closed: the lowest")
    lowest.close()
    eq(api.nvim_get_current_win(), file, "and from there the file")

    -- a list that is mounted anew for another layout, over the old one
    start()
    local current = mount()
    for _ = 1, 3 do
      local anew = mount()
      current.close()
      current = anew
    end
    current.close()
    eq(api.nvim_get_current_win(), file, "mounted anew three times")

    start()
    lower = mount()
    upper = mount()
    lower.close()
    api.nvim_set_current_win(other)
    upper.close()
    eq(api.nvim_get_current_win(), other, "a group without the focus does not move it")

    start()
    lower = mount()
    mount()
    lower.close()
    vim.cmd("quit") -- not by the handle
    eq(api.nvim_get_current_win(), file, "the same for a window that closes by `:q`")
  end)

  for _, group in ipairs(open) do
    pcall(group.close)
  end
  if api.nvim_tabpage_is_valid(tab) then
    api.nvim_set_current_tabpage(tab)
    vim.cmd("tabclose!")
  end
  if not fine then
    error(err, 0)
  end
end
