-- TESTS/ui_kit_viewer_help_spec.lua -- `?` in a kit.viewer: the view stays open behind the sheet that explains
-- its keys, and is dismissed by a focus change as before once the sheet is gone.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  local open = [[
    view = kit.viewer({
      lines = { "text" },
      title = "Report",
      close_on_focus_lost = ...,
      keys = { { lhs = "r", desc = "Refresh", run = function() got[1] = "r" end } },
    })
    function in_view() return vim.api.nvim_get_current_win() == view.winid end
    function floats()
      return #vim.tbl_filter(function(w)
        return vim.api.nvim_win_get_config(w).relative ~= ""
      end, vim.api.nvim_list_wins())
    end]]

  typed.with(function(child)
    child.lua(open, true)
    child.type("?")
    eq(child.wait("floats() == 2"), true, "the sheet is open and the view too")
    eq(child.lua("return in_view()"), false, "the focus is in the sheet")
    child.type("q")
    eq(child.wait("floats() == 1 and in_view()"), true, "q closes the sheet, the focus is back")
    child.type("r")
    eq(child.wait("got[1]"), "r", "the key just read about works")
    child.type("?")
    child.type("q")
    child.type("<C-w>w")
    eq(child.wait("floats() == 0"), true, "leaving the view still dismisses it")

    child.lua(open, true)
    child.type("?")
    child.type("<C-w>w")
    child.lua("vim.api.nvim_set_current_win(vim.fn.win_getid(1))")
    eq(child.wait("floats() == 0"), true, "leaving from the sheet dismisses both")
  end)

  typed.with(function(child)
    child.lua(open, false)
    child.type("?")
    child.type("q")
    child.type("<C-w>w")
    eq(child.wait("floats() == 1"), true, "a view that stays on focus loss still does")
  end)
end
