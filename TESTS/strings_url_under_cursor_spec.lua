-- TESTS/strings_url_under_cursor_spec.lua — lib.lua.strings.links.url_under_cursor: where a bare URL ends

return function(H)
  local at = require("lib.lua.strings.links").url_under_cursor

  local function url(line)
    return at(line, (line:find("http", 1, true)))
  end

  H.eq(
    url("https://de.wikipedia.org/wiki/Über x"),
    "https://de.wikipedia.org/wiki/Über",
    "umlaut"
  )
  H.eq(
    url("(see https://en.wikipedia.org/wiki/Foo_(bar))."),
    "https://en.wikipedia.org/wiki/Foo_(bar)",
    "its own parentheses stay, the sentence's go"
  )
  H.eq(url("[x](https://e.com/a)"), "https://e.com/a", "a markdown link")
  H.eq(url('"https://e.com/a", then'), "https://e.com/a", "double quotes")
  H.eq(url("`https://e.com/a`"), "https://e.com/a", "code span")
  H.eq(url("„https://e.com/a“"), "https://e.com/a", "typographic quotes")
  H.eq(url("https://e.com/a… and"), "https://e.com/a", "a trailing ellipsis")
  H.eq(url("https://e.com/a\194\160b"), "https://e.com/a", "a no-break space ends it")
end
