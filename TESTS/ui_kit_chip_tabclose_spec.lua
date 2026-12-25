-- TESTS/ui_kit_chip_tabclose_spec.lua -- a chip survives :tabclose. Its window sits on the tabpage that is closed and
-- goes with it; following the user only looked at chips that still had one.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  dofile(dir .. "/typed_child.lua").with(function(child)
    child.lua([[
      chip = require("lib.nvim.ui.kit.chip")
      visible = true
      chip.mount({ id = "a", text = "hello", visible = function() return visible end })]])
    child.type(":tabnew<CR>")
    H.eq(child.wait("#chip.active() == 1"), true, "it follows onto the new tabpage")
    child.type(":tabclose<CR>")
    H.eq(child.wait("#chip.active() == 1"), true, "and back when that one is closed")

    -- hidden stays hidden, also when its window had been lost before
    child.type(":tabnew<CR>")
    H.eq(child.wait("#chip.active() == 1"), true, "it follows once more")
    child.lua([[vim.cmd("only!") visible = false chip.refresh("a")]])
    child.type(":tabclose<CR>")
    H.eq(child.lua("return #chip.active()"), 0, "a hidden chip does not come back")
  end)
end
