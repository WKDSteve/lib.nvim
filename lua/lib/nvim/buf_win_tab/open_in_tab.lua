---@module 'lib.nvim.buf_win_tab.open_in_tab'
--- Open a new tab page that shows `bufnr`, without a buffer of its own.
---
--- `:tabnew` starts the tab on a new empty buffer without a name. Showing another buffer there leaves that one in the
--- buffer list, and nobody can tell it from an empty buffer the user opened, so it cannot be cleaned up afterwards
--- either. `:tab sbuffer` opens the tab on the buffer itself.
---
--- ```lua
--- local win, err = require("lib.nvim.buf_win_tab.open_in_tab")(bufnr)
--- require("lib.nvim.buf_win_tab.open_in_tab")(bufnr, { last = true })  -- after the last tab, not after this one
--- ```

---@class Lib.BufWinTab.OpenInTabOpts
---@field last? boolean  put the tab at the end (`:$tab`) instead of after the current one

---@param bufnr integer
---@param opts? Lib.BufWinTab.OpenInTabOpts
---@return integer|nil win  the window of the new tab, now the current one; nil when it could not be done
---@return string|nil err
return function(bufnr, opts)
  local before = vim.api.nvim_get_current_tabpage()
  local from = vim.api.nvim_get_current_buf()
  -- 'switchbuf' (useopen, usetab) would go to a window that shows the buffer already
  local switchbuf = vim.o.switchbuf
  vim.o.switchbuf = ""
  local ok, err =
    pcall(vim.cmd, ("silent %stab sbuffer %d"):format(opts and opts.last and "$" or "", bufnr))
  vim.o.switchbuf = switchbuf

  local win = vim.api.nvim_get_current_win()
  if vim.api.nvim_get_current_tabpage() ~= before then
    if vim.api.nvim_win_get_buf(win) == bufnr then
      if from == bufnr then
        -- Neovim sees no buffer change then and fires none, but the buffer is new to this tab: a tabline that keeps
        -- a list per tab (`vim.t.bufs`) learns it from here, as it did after `:tabnew`
        vim.api.nvim_exec_autocmds("BufEnter", { buffer = bufnr, modeline = false })
      end
      return win
    end
    -- half way: a tab on something else is of no use to anybody
    pcall(vim.cmd, "silent! tabclose")
    if vim.api.nvim_tabpage_is_valid(before) then
      pcall(vim.api.nvim_set_current_tabpage, before)
    end
  end
  return nil, ok and ("buffer %d was not shown"):format(bufnr) or tostring(err)
end
