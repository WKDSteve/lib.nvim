# `lib.nvim.fs.json`

Read/write JSON files, built on `lib.nvim.json` for the actual
encode/decode (see that module if you need to decode a JSON string that
isn't coming from a file — an HTTP response body, say). Writes are atomic:
content is written to a sibling temp file unique per write (`*.tmp`), then renamed over the
destination.

## Usage

```lua
local json = require("lib.nvim.fs.json")

local ok, err = json.write("/tmp/state.json", { count = 1, tags = { "a", "b" } })

local tbl, err2 = json.read("/tmp/state.json")
-- tbl = { count = 1, tags = { "a", "b" } }
```

## Returns

| Function            | Returns                 | Meaning                                            |
|----------------------|--------------------------|------------------------------------------------------|
| `M.read(path)`        | `table\|nil, string\|nil` | Decoded table, or `nil` + error (`"read failed: ..."` or `"invalid JSON: ..."`); a leading UTF-8 BOM (PowerShell `Out-File` writes one) is stripped first |
| `M.write(path, tbl)`  | `boolean, string\|nil`   | `true` on success, or `false` + error message         |
| `M.tmp_path(path)`    | `string`                 | A fresh temp path next to `path`, as `M.write` uses   |

## Atomicity

`M.write` encodes `tbl` and hands the text, with a final newline, to
[`lib.nvim.fs.write.atomic`](../write/atomic/README.md): a temp file, flushed, then
renamed over `path`. That module says what happens to links, hard links, a
write-protected file and a file another program holds open. Data that cannot be
encoded and a write that fails leave the file as it is.

The temp file is `M.tmp_path(path)` (`state.json` ->
`state.<pid>-<n>-<hrtime>.json.tmp`), so two Neovim instances writing the same file
never share one, and a sweeper matching `*.json.tmp` still finds a write a crash
left behind.
