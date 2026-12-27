-- TESTS/deps_buffer_name_spec.lua -- the deps report's scratch buffer has a URL name every Neovim keeps as it is.

return function(H)
  local view = require("lib.nvim.deps.view")
  local buf, win = view.show_split("demo", { tools = {}, errors = {}, warnings = {} })
  local name = vim.api.nvim_buf_get_name(buf)
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_close(win, true)
  end
  vim.api.nvim_buf_delete(buf, { force = true })
  -- Neovim 0.11 knows a URL scheme of letters, digits and "-" only: with a "." the name is taken for a file below cwd
  H.eq(name:match("^%a[%a%d%-]*://") ~= nil, true, "the name is a URL: " .. name)
  H.eq(name, "lib-deps://demo", "and it is not expanded to a path")
end
