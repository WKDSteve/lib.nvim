-- TESTS/ui_kit_typed_ahead_query_spec.lua -- a query and <CR> typed in one go pick from the list of that query.
-- Neovim fires no TextChangedI while more keys are waiting, so the list was still the unfiltered one.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  typed.with(function(child)
    child.lua([[
      kit.picker({
        items = { "first", "second", "third" },
        on_submit = function(_, _, item) got[1] = item end,
      })]])
    child.type("third<CR>")
    H.eq(child.wait("got[1]"), "third", "picker")

    child.lua([[
      handle = kit.compare({
        items = { "first", "second", "third" },
        render = function(item, surf) surf:set_lines({ item }) end,
        on_close = function(a) got[2] = a end,
      })]])
    child.type("third<CR>")
    child.wait("handle.state() == 'marked'")
    child.type("<Esc>")
    H.eq(child.wait("got[2]"), "third", "compare")
  end)
end
