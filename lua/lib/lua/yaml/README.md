# `lib.lua.yaml`

A **deliberately minimal**, dependency-free YAML-ish decoder, pure Lua. Not
spec-complete: multi-document streams (`---`/`...`, `--- a: 1`), anchors/aliases (also
inside flow collections and after a tag), block scalars (`|`/`>`) and one-line
nested lists (`- - a`), flow collections over several lines and a lone carriage
return are refused with the line; flow collections
(`[]`/`{}`) and tags stay strings. A leading byte order mark and one bare `---`
line in front of the content are kept in front. See the module doc comment in
`init.lua`.

A list item `- name: x` followed by lines at the column of `name` is one map,
and is written back in that form:

```yaml
- name: x
  val: y
```

Refused: such lines after a tab behind the `-`, or in an item with a `? ` key.

`key: value` needs a blank after the colon (`http://host` and `12:30` are
scalars), a repeated key or a tab in the indentation is an error. So is a
document nested deeper than 200 levels of blocks (the error names the line);
the encoder has the same limit.

YAML `null`/`~`/empty values decode to `lib.lua.null.NULL`: a key without a
value stays a key.

Decoding and encoding again keeps the data. The spelling of a key or scalar
the encoder would write differently (`1.10`, `0x1A`, `'quoted'`, `~`) is kept
on the table's metatable and written back while the value is unchanged.
Comments are not kept, so encoding a document that had any is an error (naming
the first comment's line) unless `drop_comments = true`. Copying values into new tables loses both.

The spellings of list items belong to their positions. They are used only while
the list has the length it had and every position still holds the value that was
read (a map or list only has to be one still). After an item was removed, added,
moved or changed, the whole list is written without them: needless quotes go.
Numbers keep their spelling by value (`1.10`, `1.0` stays a float, an integer
beyond 2^53 keeps its digits), also for an equal number that was added; a value
read once as integer and once as float (`1` and `1.0`), or a big one in two
spellings, is an error. A string in
such a list that may have been written bare as something else (`[1]`, `{a: 1}`,
`!x`, `True`, `.inf`) is an error, because quoting it could turn a list into a
string and writing it bare a string into a list. YAML 1.1 words (`yes`, `on`,
`12:30`, a date) stay quoted if they were, and are an error if the list had them
both ways. Two equal strings that only differed in spelling and swapped places
cannot be told apart, and are written as before.

A caller that moves items and puts a new `__yaml_raw` table on the list, with
each spelling at the new position of its item, keeps them (`data.nvim`'s
`filter --tree` does that). A spelling is used only if, read back, it is exactly
the value at its position.

That is also the way out of the refusals for a changed list, which name the list
and the item (`cannot write list item 1 "{x: 1}" of the list at a.l: ...`):

```lua
getmetatable(doc.a.l).__yaml_raw = { [1] = { value = "{x: 1}", text = "{x: 1}" } }
-- text = "'{x: 1}'" writes it quoted
```

Give every other item whose spelling is to stay an entry too (`1.0`). For a list
that has become a map, also set `__yaml_read = nil`. A string the document had
both bare and quoted takes the same kind of entry, under its key or index, on the
table that holds it. The other refusals name the place and what to change.

Two keys that are written as one text (`[1]` next to `["1"]`) are an error:
the document could not be read back.

## Lists with holes

A list with a gap (`list[2] = nil`) is an error that names the place
(`cannot write the list at a.b: item 2 is missing (a hole)`); use
`table.remove`. A table counts as a list here when all its keys are whole
numbers from 1 on and it was read as a list, has `[1]`, or fills at least half
of `1..highest`. Anything else is a map: `{ [200] = "ok", [404] = "no" }`, a
map with a text key next to the numbers, and every decoded map (`1: a`), whose
keys are strings.

A sparse map with number keys that counts as a list by this rule
(`{ [2] = "two" }`) is refused too; give the keys as text
(`{ ["2"] = "two" }`), which is also what reading `2: two` returns, so whatever
the decoder returns can be written back.

## Usage

```lua
local yaml = require("lib.lua.yaml")

local text = [[
name: demo
version: 2
enabled: true
tags:
  - alpha
  - beta
nested:
  host: localhost
  port: 8080
]]

local data, err = yaml.simple_parse(text)
-- err = nil
-- data = {
--   name = "demo",
--   version = 2,
--   enabled = true,
--   tags = { "alpha", "beta" },
--   nested = { host = "localhost", port = 8080 },
-- }
```

## Returns

| # | Type            | Meaning                                                  |
|---|------------------|-----------------------------------------------------------|
| 1 | `table\|nil`      | Decoded data on success, `nil` on malformed input          |
| 2 | `string\|nil`     | `nil` on success, error message (e.g. bad indentation) otherwise |

## Encoding ([`encode.lua`](encode.lua))

The counterpart to `simple_parse`, covering the same subset (no anchors, no
flow style, no block scalars). Encoder output is decoder input — checked
against `simple_parse` in `TESTS/`, not just eyeballed.

```lua
yaml.encode({ name = "Ana", tags = { "a", "b" } })
-- "name: Ana\ntags:\n  - a\n  - b"

yaml.encode(value, { indent = 4 })  -- 4 spaces per level instead of 2
```

- Strings are quoted (single quotes) only when a bare word would decode
  differently (`"true"`, `"42"`, `"null"`, one containing `": "` or `" #"`,
  ...). Keys are quoted only where the bare word would not read back as a key,
  or starts with a YAML indicator (`!`, `%`, `@`, `? `, ...).
- A string that was not decoded from YAML (built in Lua, or read from JSON) is
  also quoted where a YAML reader would take the bare word for something else
  (`[1]`, `{a: 1}`, `!x`, `True`, `NULL`, `.inf`, `0o17`), although
  `simple_parse` would read it back as the same string. In a decoded document
  those stay bare (not in a list that changed, see above): there they are the
  source text of a flow collection, a tag
  or a word. YAML 1.1 words (`yes`, `no`, `on`, `off`) are written bare.
- A decoded document notes how it wrote such strings. One it only had quoted
  (`'[1]'`, `'True'`, `'yes'`) stays quoted where it is moved to: another key, a
  nested map, a list built in Lua. Flow or tag text it only had bare
  (`{x: 1}`, `!t ["a # b"]`) stays bare there, if `- <text>` reads back as
  exactly it. One it had both bare and quoted is an error
  at a new place (`[1]`, `True`), or quoted there (YAML 1.1 words). Unchanged
  places are written as read. Two equal strings that swap places cannot be told
  apart.
- `lib.lua.null.NULL` (the shared sentinel — see that module) encodes as the
  bare word `null` and decodes back as the sentinel. An *empty* nested table
  (`{}`) has no inline form in this subset and is emitted as a bare `key:`/`-`
  line, which decodes as `NULL`.
- A map in a list that was read as `- key: value` keeps that form (with an
  `indent` of 1 it cannot and gets the bare `-`); a map built in Lua is written as
  a bare `-` followed by an indented block.
