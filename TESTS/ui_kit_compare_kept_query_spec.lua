-- TESTS/ui_kit_compare_kept_query_spec.lua -- kit.compare keeps the query when the first item is marked, and typing
-- goes on at its end.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  dofile(dir .. "/typed_child.lua").with(function(child)
    child.lua([[
      handle = kit.compare({
        items = { "abc", "abd" },
        render = function(item, surf) surf:set_lines({ item }) end,
      })]])
    child.type("ab<CR>")
    H.eq(child.wait("handle.state() == 'marked'"), true, "the first item is marked")
    child.type("d")
    H.eq(child.lua("return vim.api.nvim_get_current_line()"), "abd", "typing goes on after 'ab'")
  end)
end
