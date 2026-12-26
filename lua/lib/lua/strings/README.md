# `lib.lua.strings`

Aggregates every string helper under `lib.lua.strings.*` onto one flat table.
Pure Lua throughout — no `vim` API — so it works outside Neovim too.
`init.lua` does the flattening itself, with eager `require`s.

```lua
local strings = require("lib.lua.strings")
```

## Core: trim / split / case / pad ([`core.lua`](core.lua))

```lua
strings.trim("  hi  ")                  --> "hi"
strings.starts_with("hello", "he")      --> true
strings.ends_with("hello", "lo")        --> true
strings.contains("hello", "ell")        --> true
strings.split("a,b,,c", ",")            --> { "a", "b", "", "c" }
strings.join({ "a", "b" }, "-")         --> "a-b"
strings.replace_all("aXaXa", "X", "-")  --> "a-a-a"
strings.normalize_ws                    --> nil (see below)
strings.capitalize("foo")               --> "Foo"
strings.uncapitalize("Foo")             --> "foo"
strings.slugify("Hello, World!")        --> "hello-world"
strings.kebab_case("Hello World")       --> "hello-world"
strings.snake_case("Hello World")       --> "hello_world"
strings.camel_case("foo bar-baz")       --> "fooBarBaz"
strings.pad_start("7", 3)               --> "  7"
strings.pad_end("7", 3)                 --> "7  "
strings.pad_center("7", 3)              --> " 7 "
strings.indent("a\nb", 2)               --> "  a\n  b"
strings.is_empty_or_space("  ")         --> true
strings.count_lines("a\nb\nc")          --> 3
strings.nul_safe("a\0b")                --> "a\1b"
strings.strip_bom("\239\187\191{}")    --> "{}", true
```

`normalize_ws` is currently **not** on the aggregator: `init.lua` overwrites it
with a field `links.lua` does not have. Use
`require("lib.lua.strings.core").normalize_ws("  a   b  ")` (`"a b"`) or
`lib.lua.strings.transform`.

`trim`/`is_empty_or_space` tolerate non-string input (`trim(nil) == ""`,
`is_empty_or_space(nil) == true`); the rest assume a real string, but for
`nul_safe`, which hands anything that is not a string back unchanged.

`strip_bom(s)` drops one leading UTF-8 byte order mark (EF BB BF, which PowerShell's
`Out-File` writes) and returns the text and whether there was one. It is pure (no
`vim`), so engines that also run in wasmoon can use it.

`nul_safe` is for text that is about to be *measured or split* by a `vim.fn`
function (`strdisplaywidth`, `strchars`, `strcharpart`, `split`): a NUL byte in a
Lua string reaches `vim.fn` as a Blob and raises E976. It swaps each NUL for an SOH
(`\1`) — one byte, one character and two display cells, like the `^@` a NUL is drawn
as — so offsets and widths come out as they would for the NUL. Measure the result;
keep the original for what is stored or handed back. `lib.nvim.ui.kit` and
`lib.nvim.window.make_scratch` use it for every width they take of caller text.

**Gotcha:** `kebab_case`/`snake_case` only insert a separator at an existing
word boundary (start of string, or right after whitespace/`_`/`-`) that is
followed by an uppercase letter — they do **not** split a contiguous
camelCase/PascalCase run. `kebab_case("FooBar baz")` is `"foobar-baz"`, not
`"foo-bar-baz"`, and `kebab_case("fooBarBaz")` (no separators at all) is
`"foobarbaz"` with no dashes inserted. The underlying pattern is
`s:gsub("%f[%w]%u", "-%1")`: the frontier `%f[%w]` only fires on a transition
*into* a word character, so an uppercase letter preceded by another word
character (as in the `B` of `FooBar`) never matches.

`strings.dedent("  a\n  b")` strips the common leading whitespace shared by
every non-blank line (`"a\nb"`); `strings.dedent("  a\n    b")` only strips
the smaller common indent, preserving relative nesting (`"a\n  b"`). A string
with no common leading whitespace is returned unchanged.

## Patterns ([`patterns.lua`](patterns.lua))

```lua
strings.escape_lua_magic("a.b*c")      --> "a%.b%*c"
strings.find_plain("a.b", ".")         --> 2, 2   (plain find, no pattern magic)
strings.replace_plain("a.b.c", ".", "-")  --> "a-b-c"
strings.surround("x", "[", "]")        --> "[x]"
strings.strip_ansi("\27[31mred\27[0m") --> "red"
```

`strip_ansi` strips SGR color codes, OSC sequences terminated by BEL, stray
NUL bytes, and a broader CSI-like catch-all — tuned for raw subprocess relay
output, not just simple colored text.

## Links ([`links.lua`](links.lua))

```lua
strings.uri_decode("a%20b")              --> "a b"
strings.normalize_anchor("# Hello, World!")  --> "hello-world"
strings.has_scheme("mailto:x@y.com")     --> true
strings.is_web_url("https://x.com")      --> "https://" (truthy; also ftp://, mailto:), else nil
strings.url_under_cursor(line, col)      --> URL string under `col`, or nil
```

`url_under_cursor` matches `<https://...>` autolinks first, then bare
`https?://` URLs, trimming trailing punctuation (`)`, `]`, `.`, `,`, `;`,
`:`) off a bare-URL match.

## UTF-8 ([`utf8.lua`](utf8.lua))

Pure arithmetic (no bitwise ops) — works unmodified on Lua 5.1/LuaJIT.

```lua
strings.utf8_char_len(0xE2)     --> 3   (byte length implied by the lead byte)
strings.utf8_encode(0x1F600)    --> "😀" (4-byte UTF-8 string)
strings.utf8_decode("é", 1)     --> 233, 3   (codepoint, next byte index)
for cp, i in strings.utf8_iter("héllo") do ... end
strings.utf8_scrub("a" .. string.char(255) .. "b")  --> "a?b", 1  (invalid byte -> "?", one per byte, plus the count)
```

`utf8.scrub(str, repl?)` returns `clean, replaced`; valid input comes back as the same string with `0`.
Invalid: a stray continuation byte, `0xC0`/`0xC1`, `0xF5-0xFF`, a sequence cut short, an overlong form
(`E0 80 80`), a UTF-16 surrogate (`ED A0 80`) and anything above U+10FFFF (`F4 90 80 80`).
`utf8.valid_len(str, i)` is the underlying check: the length of the valid sequence at `i`, or `nil`.
`safe.utf8` is `scrub` without the count.

## Encoding ([`encoding.lua`](encoding.lua))

```lua
strings.url_encode("a b/c")     --> "a%20b%2Fc"
strings.url_decode("a%20b")     --> "a b"
strings.base64_encode("hi")     --> "aGk="
strings.base64_decode("aGk=")   --> "hi"
```

## Distance ([`distance.lua`](distance.lua))

```lua
strings.levenshtein("kitten", "sitting")  --> 3
strings.similarity("kitten", "sitting")   --> 0.571... (1 - distance/max_len)
```

## Format ([`format.lua`](format.lua))

```lua
strings.format_bytes(1536)          --> "1.5 KB"
strings.format_bytes(1536, 0)       --> "2 KB"
strings.format_number(1234567)      --> "1,234,567"
strings.format_number(-42, ".")     --> "-42"
```

## Location parsing ([`location.lua`](location.lua))

```lua
strings.parse_location("src/a.lua:10:4")   --> { path = "src/a.lua", line = 10, col = 4 }
strings.parse_location("src/a.lua:10")     --> { path = "src/a.lua", line = 10, col = nil }
strings.parse_location("src/a.lua(10:4)")  --> same, "(line:col)" form
strings.parse_location("src/a.lua +10")    --> "path +line" form (grep/compiler-style)
strings.parse_location("nonsense")         --> nil
```

## Case shape ([`case.lua`](case.lua))

Complements `core.lua`'s case-*format* helpers: this is about detecting and
reapplying a word's existing shape, and about sentence-/title-casing whole
strings, not reformatting identifiers.

```lua
strings.case_shape("HELLO")          --> "upper"
strings.case_shape("Hello")          --> "capital"
strings.case_shape("hello")          --> "lower"
strings.case_shape("hELLo")          --> "mixed"
strings.apply_shape("world", "capital")  --> "World"
strings.identifier_style("fooBar")   --> "camel"   ("FooBar" "pascal", "Foo" "title", "FOO_BAR" "upper", "foo_bar" "lower")
strings.apply_style("baz_qux", "camel")  --> "bazQux"   (re-cases a replacement like the token it replaces)
                                    -- letter case is ASCII only; non-ASCII letters stay in their word unchanged, punctuation separates words
strings.change_case("hello world", "title")     --> "Hello World"
strings.change_case("Hello World", "sentence")  --> "Hello world"
strings.change_case("über größe", "title")      --> "Über Größe"   (ASCII and Latin-1 letters change case)
```

## Wrap ([`wrap.lua`](wrap.lua))

```lua
strings.center_text("hi", 6)                --> "  hi  "
strings.center_text_lines({ "a", "bb" }, 4) --> { " a  ", " bb " }
```

## Display width ([`width.lua`](width.lua))

Everything above measures strings in **bytes**, which is correct for ASCII
and wrong for everything else: `#"日本"` is 6, but it occupies 4 terminal
columns. `width.lua` is the column-aware counterpart.

```lua
strings.display_width("日本")           --> 4  (6 bytes, 2 chars, 4 columns)
strings.display_width("a\tb")           --> 9  (tab advances to the next stop)
strings.display_width("a\tb", { tabstop = 4 }) --> 5
strings.char_width(0x65E5)              --> 2  (CJK)
strings.char_width(0x0301)              --> 0  (combining accent)
strings.truncate("日本語テキスト", 6)    --> "日本語", 6
strings.truncate("abcdefgh", 5, { ellipsis = "..." })  --> "ab...", 5
```

Padding lives on the submodule rather than the aggregator, because
`pad_start`/`pad_end`/`pad_center` on the aggregator are already taken by
the byte-based `core.lua` versions and silently swapping their semantics
would change existing callers' output:

```lua
strings.width.pad_end("日本", 6)    --> "日本  "   (column-aware)
strings.pad_end("日本", 6)          --> "日本"      (byte-based: 6 bytes already)
```

`truncate` never splits a character, and fits its `ellipsis` *inside* the
budget rather than overflowing it. A double-width character that would
straddle the limit is dropped whole, so a result can come out one column
narrower than requested.

**Inside Neovim, prefer `vim.fn.strdisplaywidth()`** — it is authoritative
and handles `'ambiwidth'`, `'listchars'` and the complete Unicode tables.
This module exists because `lib.lua.*` is editor-independent by definition
and cannot call `vim.fn`, and because `vim.fn` is unavailable in a
fast-event context where a pure-Lua helper still works. Its width tables
are a hand-maintained approximation covering the ranges that actually turn
up in source, filenames and UI strings; a codepoint outside them is
measured as single-width rather than raising.

## Remove prefix ([`remove_prefix.lua`](remove_prefix.lua))

```lua
strings.remove_prefix("vim.api.nvim_buf_set_lines", { "vim.api.", "vim.fn." })
  --> "nvim_buf_set_lines"
strings.remove_prefix("vim.fn.expand(...)")  -- list arg omitted -> {} -> no-op
```

Called with no second argument (or a non-table), it is a no-op — the default
blacklist (`vim.api.`, `vim.fn.`, `vim.uv.`) only applies when the caller
passes it explicitly, unlike most other helpers in this module which apply
their own defaults.

## Hex to string ([`convert/hex_to_string.lua`](convert/hex_to_string.lua))

```lua
strings.hex_to_string("F0056")  --> the UTF-8 character at that codepoint
strings.hex_to_string("0")      --> "" (codepoint 0 / invalid hex both yield "")
```

Converts a hex codepoint string (upper or lower, no `"0x"` prefix) to its
UTF-8 character, via `lib.lua.strings.utf8.encode` — pure Lua, no
`vim.fn.nr2char`.

## Also see

`lib.lua.strings.transform` ([`transform/README.md`](transform/README.md))
re-exports a smaller subset of the functions above (casing/padding/trim only)
for callers that want just text transforms without the rest of this surface.
