# lib.nvim.anonymize

Replace what identifies someone by a `[...]` placeholder, so a log or a mail can be handed on.

It finds **shapes**, not names: an address, a number, a path, a secret. A person or a company in running text stays
unless the caller names it (`opts.known`). The result helps the one who reads it over; it promises nothing.

```lua
local anonymize = require("lib.nvim.anonymize")

local out, counts = anonymize.redact(text, {
  known = { { "Acme Widgets", "[Account]" } }, -- exact strings, any letter case
  keep_hosts = { "wiki.example.org" }, -- beside the public documentation hosts
})
```

| option | default | meaning |
|---|---|---|
| `known` | none | `{ value, placeholder }` pairs, replaced before anything else |
| `locations` | `true` | profile paths, UNC and URL hosts, IP and MAC addresses |
| `keep_hosts` | none | hosts that stay, beside `locations.KEEP_HOSTS` |
| `phone_labels` | `PHONE_LABELS` | words a number without `+`/`00` follows |

`counts` names what was replaced (`secrets`, `emails`, `hosts`, `user_paths`, `ipv4`, ...), only what was found.

## The passes

For a caller with its own order. Each takes an optional `sink` (a list, or a function
`fn(placeholder, value)`) that is told what was replaced.

| module | functions |
|---|---|
| `contact` | `phones`, `hours` (a time range with its zone), `emails`, `domains` |
| `locations` | `redact` |
| `secrets` | `redact` (after a label, in a URL query), `userinfo` |
| `known` | `replace_known`, `replace_forms`, `fold_case` |
| `placeholders` | `count`, `spans` |

Requires Neovim (`vim.fn.tolower` for letters beyond ASCII).
