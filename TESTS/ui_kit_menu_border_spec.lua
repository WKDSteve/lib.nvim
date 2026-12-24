-- TESTS/ui_kit_menu_border_spec.lua -- the group frames of a kit.menu follow every form of border `nvim_open_win`
-- takes: cells with a highlight (which raised an error) and lists that are repeated.

return function(H)
  local kit = require("lib.nvim.ui.kit")
  local with_hl = {}
  for i, glyph in ipairs({ "1", "=", "2", "!", "3", "=", "4", "!" }) do
    with_hl[i] = { glyph, "FloatBorder" }
  end
  for want, border in pairs({
    [" 1= G 2 , ! x  ! , 4====3 "] = with_hl,
    [" += G + , ! x  ! , +====+ "] = { "+", "=", "+", "!", "+", "=", "+", "!" },
    [" *= G * , = x  = , *====* "] = { "*", "=" },
  }) do
    local surf = assert(kit.menu({
      theme = { border = border },
      items = { { __heading = true, name = "G" }, { name = "x" } },
    }))
    local lines = vim.api.nvim_buf_get_lines(surf.bufnr, 0, -1, false)
    surf:close()
    H.eq((table.concat(lines, ",")), want, vim.inspect(border))
  end
end
