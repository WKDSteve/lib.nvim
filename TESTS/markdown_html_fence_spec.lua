-- TESTS/markdown_html_fence_spec.lua — lib.lua.markdown_html: where a fenced block ends

return function(H)
  local md = require("lib.lua.markdown_html")

  H.eq(
    md.to_html({ "````", "```", "x", "```", "````", "after" }),
    "<pre><code>```\nx\n```</code></pre>\n<p>after</p>",
    "a shorter run is content"
  )
  H.eq(
    md.to_html({ "~~~", "~~~lua", "~~~ ", "after" }),
    "<pre><code>~~~lua</code></pre>\n<p>after</p>",
    "a line with text behind the mark closes nothing"
  )
  H.eq(
    md.to_html({ "~~~~", "~~~", "~~~~~\r", "after" }),
    "<pre><code>~~~</code></pre>\n<p>after</p>",
    "a longer run closes, with a CR too"
  )
  H.eq(
    md.to_html({ "```a``` is code", "", "after" }),
    md.to_html({ "```a``` is code" }) .. "\n<p>after</p>",
    "a backtick in the info string: no fence"
  )
  H.eq(md.to_html({ "```a``` is code" }):find("<pre>", 1, true), nil, "no block")
end
