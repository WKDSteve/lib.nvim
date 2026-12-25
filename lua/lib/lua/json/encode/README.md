# `lib.lua.json.encode`

Pure-Lua JSON encoder — the actual counterpart to `lib.lua.json.decode`.
Editor-independent by design (no `vim` API call), so it works in plain Lua,
LuaJIT and Neovim; the one thing it takes from a host is its empty-object
marker (see *tables* below). `vim.json.encode` is deliberately **not** used
internally, even when available — this module guarantees the same output on
every platform/runtime rather than inheriting whatever `vim.json.encode`
happens to do.

The module table is callable: `require(...)(value)` is the same as
`require(...).encode(value)`.

## Usage

```lua
local encode = require("lib.lua.json.encode")

encode({ a = 1, list = { 1, 2, 3 } })   --> '{"a":1,"list":[1,2,3]}'
encode.pretty({ a = 1 })                --> '{\n  "a": 1\n}'  (2-space indent)
encode({ a = 1 }, { indent = 4 })       --> 4-space indent
encode({ b = 2, a = 1 }, { sort_keys = false })  -- key order becomes unspecified
```

Both `encode` and `pretty` return `encoded_string, nil` on success, or
`nil, err_message` on failure — the encoder never throws.

## Semantics

* **strings** — escaped per RFC 8259, control characters as `\u00XX`.
* **numbers** — integers render without a trailing `.0`, other values in the
  shortest spelling that reads back as the same double. `NaN`/`Infinity` are a
  hard error (`nil, "cannot encode NaN"` / `"cannot encode Infinity"`), and so
  is a number above `2^53` and up to `2^64` in size: a double does not hold
  every integer there, so an ID read from text has most likely lost digits.
  Keep such IDs as strings.
* **booleans / `nil`** — `true`/`false`/`null`. A bare top-level `nil` encodes
  to `"null"`.
* **tables** — contiguous `1..n` integer keys encode as a JSON array
  (empty table `{}` also encodes as `"[]"`, mirroring
  `decode.is_array_like`'s treatment of `{}` as array-like), except an empty
  table carrying Neovim's `vim.empty_dict()` metatable, which encodes as
  `"{}"` (`vim.json.decode` returns that for `{}`, so decode followed by
  encode keeps `{}` and `[]` apart; a marked table that has been filled is
  encoded by its keys as usual); anything else
  encodes as a JSON object. Object keys must be strings or numbers (any other
  key type is an error) and are stringified; by default they are **sorted**
  for deterministic output (`opts.sort_keys = false` to skip sorting). Two
  keys that are written as one text (`[1]` and `["1"]`) are an error: a reader
  would keep only one of the values.
* **lists with a hole** (`list[2] = nil`) — an error naming the place
  (`cannot encode the list at a.b: item 2 is missing (a hole)`), not an object
  with number keys, which reads back with text keys (`ipairs` then finds
  nothing). Use `table.remove`, or `lib.lua.null.NULL` to keep the place. A
  table counts as a list here when all its keys are whole numbers from 1 on and
  it has `[1]` or fills at least half of `1..highest`; anything else is a map
  (`{ [200] = "ok", [404] = "no" }`, a map with a text key next to the numbers).
  A sparse map with number keys that counts as a list by this rule
  (`{ [1] = "a", [3] = "c" }`) is written with text keys
  (`{ ["1"] = "a", ["3"] = "c" }`) or as a `vim.empty_dict()` that was filled.
  The rule is the one of `lib.lua.yaml.encode`.
* **cycles, functions, userdata, threads** — `nil, err` naming the offending
  type or "cyclic table".

## Options (`Lib.JSON.EncodeOpts`)

| Field | Default | Meaning |
| --- | --- | --- |
| `indent` | `nil` (compact) | Integer = that many spaces per level; string = literal indent unit (e.g. `"\t"`); `nil`/`0`/`""` = single-line compact output. |
| `sort_keys` | `true` | Sort object keys. |

`encode.pretty(value, opts)` is `encode` with `indent` defaulted to `2` when
the caller doesn't set one explicitly.
