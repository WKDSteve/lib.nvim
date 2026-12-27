-- TESTS/markdown_link_cursor_brackets_spec.lua — lib.nvim.markdown.link_cursor: brackets of a link's own

return function(H)
  local lc = require("lib.nvim.markdown.link_cursor")

  local function spot(text, opts)
    local s = lc.locate(text, opts)
    return s and (s.row .. ":" .. s.col .. ":" .. s.kind) or nil
  end
  local at_end = { path_cursor = "end" }

  local url = "[w](https://en.wikipedia.org/wiki/Foo_(bar))"
  H.eq(spot(url, at_end), "0:" .. (#url - 1) .. ":path", "parentheses in the URL: the real end")

  local title = "[note [1]](a.md)"
  H.eq(spot(title, at_end), "0:" .. (#title - 1) .. ":path", "brackets in the title")

  H.eq(spot("[a](x(y) z", at_end), "0:7:path", "an unbalanced path is still a link")
  H.eq(spot("[ ] task [b](y)", at_end), "0:14:path", "a task box is no link")
end
