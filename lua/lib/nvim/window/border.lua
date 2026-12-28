---@module 'lib.nvim.window.border'
---The `border` for `nvim_open_win` of a float whose plugin has a default of its own: that default, but nil
---once the user has set 'winborder' (Neovim 0.11), because Neovim uses the option only for a window that
---names no border.
---
---```lua
---vim.api.nvim_open_win(buf, true, { relative = "editor", ..., border = window.border("rounded") })
---```
---@generic T: string|string[]
---@param default T
---@return T|nil
local function border(default)
  local ok, set = pcall(function()
    return vim.o.winborder
  end)
  if ok and type(set) == "string" and set ~= "" then
    return nil
  end
  return default
end

return border
