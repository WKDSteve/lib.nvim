# `lib.nvim.fs.jsonl`

Read a JSONL file (one JSON value per line) **bounded and tolerant**. A line that does not decode is counted in
`info.skipped`, never thrown; the limits keep a log that grew too large from filling the memory. Writing is
`lib.nvim.fs.write.append`; this is the reading half. Rotation is left to each plugin, since each keeps a different
amount (a number of days, the newer half over a size, the last N runs).

## Usage

```lua
local jsonl = require("lib.nvim.fs.jsonl")

local records, info = jsonl.read(path, { max_bytes = 8 * 1024 * 1024, max_line_bytes = 64 * 1024, luanil = true })
if info.err then
  return -- missing, not a regular file, or could not be opened (records is empty)
end

-- one record at a time, the file is read in 64 KiB blocks and never whole
local next_record, info2 = jsonl.iter(path)
for record in next_record do
  handle(record)
end
```

## Options

| Option           | Meaning                                                                                              |
|------------------|--------------------------------------------------------------------------------------------------------|
| `max_bytes`      | Read at most this many bytes; the line cut by the limit is dropped; `info.truncated = true`             |
| `max_lines`      | Return at most this many records; `info.truncated = true` when more would have followed                 |
| `max_line_bytes` | A longer line is skipped (counted in `info.skipped`) and never held whole in memory                     |
| `luanil`         | Decode JSON `null` in objects and arrays as `nil` instead of `vim.NIL`                                  |

## Returns

`read(path, opts)` returns `records, info`; `iter(path, opts)` returns `next_record, info` (call it until it gives
`nil`, or `info.close()` to stop early). `info` is `{ skipped, truncated, bytes, err?, close }`.

- A leading UTF-8 BOM is dropped. CRLF line endings and blank lines are accepted; blank lines are not counted.
- The last line need not end with a line ending.
- A missing file gives an empty list and `info.err`, not an error.
- A read that fails part way sets `info.err` and `info.truncated`; the records read before it are returned.
