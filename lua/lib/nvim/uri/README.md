# `lib.nvim.uri`

URI encoding, decoding and file-name conversion on every Neovim version.
Neovim 0.13 renamed `vim.uri_*()` to `vim.uri.*()` and deprecated the old names;
this module takes `vim.uri.*` where the function exists and the old one
otherwise, so a plugin needs neither a version check nor a deprecated call.

```lua
local uri = require("lib.nvim.uri")

uri.encode("/a b")                        -- "/a%20b"
uri.decode("/a%20b")                      -- "/a b"
uri.from_fname("C:\\a b\\c")              -- "file:///C:/a%20b/c"
uri.to_fname("file://server/share/a")     -- "//server/share/a"
uri.from_buf(0)
uri.to_buf("file:///C:/a")
```

| here         | Neovim 0.13+          | before                 |
| ------------ | --------------------- | ---------------------- |
| `encode`     | `vim.uri.encode`      | `vim.uri_encode`       |
| `decode`     | `vim.uri.decode`      | `vim.uri_decode`       |
| `from_fname` | `vim.uri.from_fname`  | `vim.uri_from_fname`   |
| `to_fname`   | `vim.uri.to_fname`    | `vim.uri_to_fname`     |
| `from_buf`   | `vim.uri.from_buf`    | `vim.uri_from_bufnr`   |
| `to_buf`     | `vim.uri.to_buf`      | `vim.uri_to_bufnr`     |

Before 0.13, `from_fname` and `to_fname` also cover what the old functions do
not: UNC paths, relative paths, URLs passed through, the query of a `file:` URI,
and forward slashes in a drive path. `from_buf` and `to_buf` go through them.

`as_file(text)` is the `file:` URI in a text as the handler of a system reads it,
without blanks in front and without `url:`, which Windows drops
(`" URL:FILE:///C:/a"` gives `"file:///C:/a"`); `nil` for any other text. For code
that judges a link before it is opened.

`encode` keeps the characters of a path. For one component of a query string,
where `/` and `&` must be escaped too, use
`lib.lua.strings.url_encode`.
