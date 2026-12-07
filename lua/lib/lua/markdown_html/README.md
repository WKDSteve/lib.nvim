# `lib.lua.markdown_html`

Markdown to the **small HTML a rich-text field takes**: a ticket in
ServiceNow, a mail, a chat. Pasted as HTML instead of plain text, links stay
links and lists stay lists. Pair it with
[`lib.nvim.cross.copy_html_to_clipboard`](../../nvim/cross/copy_html_to_clipboard/README.md)
to put the result on the clipboard.

Pure: no `vim` API, so it runs in plain Lua 5.1 to 5.4 as well (casedesk-web
bundles it into a page).

## What it reads

Not a full Markdown engine, but the parts replies and notes use:

| Blocks | Inside text |
| --- | --- |
| headings (`#` to `######`; `# Fix in C#` keeps its `#`) | links `[text](url)`, `[text](<url>)`, a title after the URL is dropped |
| paragraphs; a line break inside one stays a `<br>` | bare URLs and `<https://...>`, without the `.` or `)` that ends a sentence |
| bullet and numbered lists, nested by indentation | `**bold**`, `__bold__`, `*italic*`, `_italic_` (not inside `snake_case`) |
| block quotes, fenced code (`` ``` `` or `~~~`) | `~~strike-through~~`, `` `code` `` |
| rules (`---`, `***`, `___`), pipe tables | images: a link to the image, or `<img>` with `{ images = true }` |

Everything that is not markup is escaped (`<`, `>`, `&`, and `"` in
attributes).

## API

```lua
local md = require("lib.lua.markdown_html")

md.to_html(lines: string[], opts?: { images?: boolean }): string   -- one block per line of the result
md.text_to_html(text: string, opts?): string                       -- the same for one text (LF or CRLF)
md.inline(text: string, in_link?: boolean, opts?): string          -- one line or table cell
```

```lua
md.text_to_html("See [the docs](https://example.com).\n\n- one\n- two")
--> <p>See <a href="https://example.com">the docs</a>.</p>
--> <ul><li>one</li><li>two</li></ul>
```

Tests: `TESTS/markdown_html_spec.lua` (also loads the module without `vim`).
