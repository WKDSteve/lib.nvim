-- TESTS/markdown_html_table_pipe_spec.lua — lib.lua.markdown_html: an escaped pipe stays in its table cell

return function(H)
  local md = require("lib.lua.markdown_html")
  local bs = string.char(92)

  local function row(line)
    local out = md.to_html({ "| h |", "|---|", line })
    return out:match("<tbody><tr>(.-)</tr></tbody>")
  end

  H.eq(row("| a " .. bs .. "| b | c |"), "<td>a | b</td><td>c</td>", "an escaped pipe")
  H.eq(row("| `x" .. bs .. "|y` |"), "<td><code>x|y</code></td>", "inside a code span")
  H.eq(row("| end " .. bs .. "|"), "<td>end |</td>", "the escaped last pipe closes nothing")
  H.eq(
    row("| a" .. bs .. bs .. "| b |"),
    "<td>a" .. bs .. bs .. "</td><td>b</td>",
    "an even run escapes nothing"
  )
  H.eq(row("| a | |"), "<td>a</td><td></td>", "an empty last cell stays")
  H.eq(row("| a | b"), "<td>a</td><td>b</td>", "a row without a closing pipe")
end
