---@module 'lib.nvim.buf_win_tab.move_buffer_to_tab'
-- Moves the current buffer into a new tab and removes it from the original tab
local api = vim.api

local cmd = vim.cmd
local fn = vim.fn
local open_in_tab = require("lib.nvim.buf_win_tab.open_in_tab")

-- Types: see @types/init.lua (Lib.BufWinTab.MoveBufToTab).

--- Moves the current buffer to the next tab or creates a new one
---@type Lib.BufWinTab.MoveBufToTab
return function()
  -- Get current buffer info
  local bufnr = api.nvim_get_current_buf()
  local cursor_pos = api.nvim_win_get_cursor(0)
  local original_tab = fn.tabpagenr()
  local total_tabs = fn.tabpagenr("$")
  local target_tab = original_tab + 1

  -- What the original tab shows instead: the alternate buffer (`bufexists("#")` asks for a buffer *named* "#"),
  -- else any other listed one that is loaded
  local alternate_bufnr
  local previous = fn.bufnr("#")
  if previous > 0 and previous ~= bufnr and fn.buflisted(previous) == 1 then
    alternate_bufnr = previous
  else
    for _, buf in ipairs(fn.getbufinfo({ buflisted = 1 })) do
      if buf.bufnr ~= bufnr and buf.loaded == 1 then
        alternate_bufnr = buf.bufnr
        break
      end
    end
  end

  local left = {} -- the windows of the original tab the buffer leaves
  for _, winid in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_buf(winid) == bufnr then
      left[#left + 1] = winid
    end
  end
  if alternate_bufnr then
    for _, winid in ipairs(left) do
      if api.nvim_win_is_valid(winid) then
        api.nvim_win_set_buf(winid, alternate_bufnr)
      end
    end
  end

  -- Move to target tab or create new one
  if target_tab <= total_tabs then
    -- Target tab exists, go there
    local here = api.nvim_get_current_tabpage()
    cmd(target_tab .. "tabnext")
    local shown, err = pcall(api.nvim_set_current_buf, bufnr)
    if not shown then
      -- E37 with 'nohidden', when the window there holds unsaved text: nothing has moved then
      api.nvim_set_current_tabpage(here)
      for _, winid in ipairs(left) do
        pcall(api.nvim_win_set_buf, winid, bufnr)
      end
      error(err, 0)
    end
  else
    -- Create a new tab at the end, on the buffer itself: no empty buffer that somebody has to clean up
    local win, err = open_in_tab(bufnr, { last = true })
    if not win then
      error(("move_buffer_to_tab: %s"):format(err), 0)
    end
  end

  -- Restore cursor position
  pcall(api.nvim_win_set_cursor, 0, cursor_pos)

  -- Nothing else to show there: the windows close (and with the last one the tab) instead of getting an empty buffer
  if not alternate_bufnr then
    for _, winid in ipairs(left) do
      if api.nvim_win_is_valid(winid) then
        pcall(api.nvim_win_close, winid, false)
      end
    end
  end
end
