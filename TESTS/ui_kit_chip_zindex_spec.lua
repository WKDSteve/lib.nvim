-- TESTS/ui_kit_chip_zindex_spec.lua -- re-mounting a shown chip with another `zindex` re-applies it to the
-- live window, like the other options.

return function(H)
  local eq = H.eq
  local api = vim.api
  local chip = require("lib.nvim.ui.kit.chip")

  local function zindex_of()
    for _, win in ipairs(api.nvim_list_wins()) do
      local cfg = api.nvim_win_get_config(win)
      if cfg.relative ~= "" then
        local line = api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, 1, false)[1]
        if line == "zz-zindex" then
          return cfg.zindex
        end
      end
    end
  end

  chip.mount({ id = "zz.zindex", text = "zz-zindex", zindex = 60 })
  eq(zindex_of(), 60, "mounted on the given zindex")
  chip.mount({ id = "zz.zindex", zindex = 90 })
  eq(zindex_of(), 90, "a new zindex reaches the shown window")
  chip.unmount("zz.zindex")
end
