-- TESTS/markdown_html_spec.lua — lib.lua.markdown_html: Markdown to the HTML a rich-text field takes.
--
-- The module is pure (no `vim`): the last block loads it in an environment without `vim` and converts with it.

return function(H)
  local md = require("lib.lua.markdown_html")

  ---@param text string
  ---@return string
  local function html(text)
    return md.to_html(vim.split(text, "\n", { plain = true }))
  end

  -- links ---------------------------------------------------------------------
  H.eq(
    html("See [the docs](https://docs.example.com/a?b=1&c=2)."),
    '<p>See <a href="https://docs.example.com/a?b=1&amp;c=2">the docs</a>.</p>',
    "links: [text](url) becomes a link, without the brackets"
  )
  H.eq(
    html("Open https://example.com/x."),
    '<p>Open <a href="https://example.com/x">https://example.com/x</a>.</p>',
    "links: a bare URL without the full stop that ends the sentence"
  )
  do
    local out = html("[https://example.com](https://example.com)")
    H.eq(select(2, out:gsub("<a ", "")), 1, "links: a URL inside a link is not linked again")
  end
  do
    local u = "https://support.example.com/x"
    local a = ('<a href="%s">%s</a>'):format(u, u)
    H.eq(
      html("**" .. u .. "**"),
      "<p><strong>" .. a .. "</strong></p>",
      "links: bold around a bare URL"
    )
    H.eq(
      html("*" .. u .. "*"),
      "<p><em>" .. a .. "</em></p>",
      "links: italic (*) around a bare URL"
    )
    H.eq(
      html("_" .. u .. "_"),
      "<p><em>" .. a .. "</em></p>",
      "links: italic (_) around a bare URL"
    )
    H.eq(
      html("**" .. u .. "**."),
      "<p><strong>" .. a .. "</strong>.</p>",
      "links: bold and a full stop"
    )
  end
  do
    local u = "https://en.wikipedia.org/wiki/Foo_(bar)"
    local a = ('<a href="%s">%s</a>'):format(u, u)
    H.eq(html(u), "<p>" .. a .. "</p>", "links: a bracket of the URL itself stays")
    H.eq(
      html("(see " .. u .. ")"),
      "<p>(see " .. a .. ")</p>",
      "links: a bracket that closes the sentence is not part of it"
    )
    H.eq(
      html("[Foo](" .. u .. ")"),
      '<p><a href="' .. u .. '">Foo</a></p>',
      "links: brackets in a link target"
    )
    H.eq(html("[Foo](<" .. u .. ">)"), '<p><a href="' .. u .. '">Foo</a></p>', "links: <target>")
  end
  H.eq(
    html('[x](https://example.com "A title")'),
    '<p><a href="https://example.com">x</a></p>',
    "links: a title stays out of the link"
  )
  H.eq(html("[x]()"), "<p>[x]()</p>", "links: [x]() is no link")
  H.eq(
    html("![shot](img/a.png)"),
    '<p><a href="img/a.png">shot</a></p>',
    "images: a link to the image by default"
  )
  H.eq(
    md.to_html({ "![shot](img/a.png)" }, { images = true }),
    '<p><img src="img/a.png" alt="shot"></p>',
    "images: an <img> with opts.images"
  )

  -- text ----------------------------------------------------------------------
  H.eq(
    html("a <script> & b"),
    "<p>a &lt;script&gt; &amp; b</p>",
    "text: escapes what is not markup"
  )
  H.eq(
    html("**b** *i* ~~s~~ `c`"),
    "<p><strong>b</strong> <em>i</em> <s>s</s> <code>c</code></p>",
    "text: bold, italic, strike-through and code"
  )
  H.eq(html("`*x* <b>`"), "<p><code>*x* &lt;b&gt;</code></p>", "text: a code span stays as it is")
  H.eq(
    html("last_reply_sent stays"),
    "<p>last_reply_sent stays</p>",
    "text: snake_case is no emphasis"
  )
  H.eq(html("one\ntwo\n\nthree"), "<p>one<br>two</p>\n<p>three</p>", "text: a line break stays")

  -- blocks --------------------------------------------------------------------
  H.eq(html("## Title"), "<h2>Title</h2>", "blocks: heading")
  H.eq(html("# Fix in C#"), "<h1>Fix in C#</h1>", "blocks: C# keeps its #")
  H.eq(html("# Title ##"), "<h1>Title</h1>", "blocks: closing hashes after a space go")
  H.eq(html("## Issue #42"), "<h2>Issue #42</h2>", "blocks: a # inside the title stays")
  H.eq(html("# #"), "<h1></h1>", "blocks: a heading of hashes only is empty")
  H.eq(html("- a\n1. b"), "<ul><li>a</li></ul><ol><li>b</li></ol>", "blocks: bullets, then numbers")
  H.eq(html("1. a\n- b"), "<ol><li>a</li></ol><ul><li>b</li></ul>", "blocks: numbers, then bullets")
  H.eq(
    html("- a\n  - b\n  1. c"),
    "<ul><li>a<ul><li>b</li></ul><ol><li>c</li></ol></li></ul>",
    "blocks: a nested change of list kind"
  )
  H.eq(
    html("- a\n  - b\n- c"),
    "<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>",
    "blocks: a nested list"
  )
  H.eq(html("1. x\n2. y"), "<ol><li>x</li><li>y</li></ol>", "blocks: a numbered list")
  H.eq(
    html("- a\n\n- b"),
    "<ul><li>a</li><li>b</li></ul>",
    "blocks: a blank line between items keeps the list"
  )
  H.eq(
    html("- a\n  more"),
    "<ul><li>a<br>more</li></ul>",
    "blocks: an indented line continues the item"
  )
  H.eq(
    html("```\na < b\n[x](y)\n```"),
    "<pre><code>a &lt; b\n[x](y)</code></pre>",
    "blocks: fenced code untouched"
  )
  H.eq(html("> said"), "<blockquote><p>said</p></blockquote>", "blocks: a quote")
  H.eq(html("a\n\n---\n\nb"), "<p>a</p>\n<hr>\n<p>b</p>", "blocks: a rule")
  do
    local out = html("| A | B |\n| --- | --- |\n| [x](https://e.com) | 2 |")
    H.ok(out:find("<th>A</th><th>B</th>", 1, true) ~= nil, "blocks: table head")
    H.ok(
      out:find('<td><a href="https://e.com">x</a></td><td>2</td>', 1, true) ~= nil,
      "blocks: table cells with a link"
    )
  end

  -- text_to_html --------------------------------------------------------------
  H.eq(md.text_to_html("one\r\ntwo"), "<p>one<br>two</p>", "text_to_html: CRLF lines")
  H.eq(md.text_to_html(""), "", "text_to_html: nothing in, nothing out")

  -- pure: no vim --------------------------------------------------------------
  do
    local path = vim.api.nvim_get_runtime_file("lua/lib/lua/markdown_html/init.lua", false)[1]
    H.ok(path ~= nil, "pure: the module is on the runtimepath")
    local chunk = assert(loadfile(path))
    local env = setmetatable({}, {
      __index = function(_, k)
        if k == "vim" then
          error("lib.lua.markdown_html touched vim", 2)
        end
        return _G[k]
      end,
    })
    setfenv(chunk, env)
    local ok, got = pcall(function()
      return chunk().to_html({
        "# T",
        "",
        "- [a](https://e.com) `c`",
        "",
        "| x |",
        "| - |",
        "| y |",
      })
    end)
    H.ok(ok, "pure: converts without vim (" .. tostring(not ok and got or "") .. ")")
    H.ok(ok and got:find("<h1>T</h1>", 1, true) ~= nil, "pure: and gives the same HTML")
  end
end
