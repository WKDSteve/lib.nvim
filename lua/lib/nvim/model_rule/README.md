# `lib.nvim.model_rule`

The general rule about AI models on this machine ("prefer Opus, no Fable"), in one
file that every tool of the family reads, with or without ai-desktop running. How
the text is understood is in [`lib.lua.model_rule`](../../lua/model_rule/README.md).

```lua
local file = require("lib.nvim.model_rule")
local model_rule = require("lib.lua.model_rule")

local now = file.read()
now.state                               --> "none", "ok" or "unreadable"
now.text, now.set_at, now.set_by        --> "prefer Opus, no Fable", "2026-12-25T12:40:00Z", "tasks"
model_rule.decide(now.rule, "fable")    --> "off", "off"

local ok, err, reason = file.write("only Sonnet", { by = "tasks", expect = now.etag })
file.write("")                          -- no rule any more
```

## The file

`<home>/.local/share/ai-family/model-rule.json`, or the file that
`AI_MODEL_RULE_FILE` names:

```json
{ "schema": 1, "text": "prefer Opus, no Fable", "set_at": "2026-12-25T12:40:00Z", "set_by": "tasks" }
```

- **One per machine**, and never below AppData: an app from a Windows package gets
  its own copy of what it writes there, which no other program sees.
- **Only the text is kept**, not what was read from it, so the two cannot disagree.
- **`read` looks at the file every time.** `rule` is never nil.

| At the path | `state` | The rule |
|---|---|---|
| nothing, or a blank text | `none` | limits nothing |
| a text | `ok` | as read |
| anything else: no JSON, another `schema`, a folder, no permission | `unreadable`, with `err` | every model in the cloud is asked about |

## Writing

`write(text, opts)` returns `ok, err, reason`. An empty text removes the file.

- `expect`: the `etag` of the `read` the person looked at. If the file changed since,
  nothing is written and `reason` is `changed`. It is a check, not a lock.
- `refused`: longer than 2000 bytes, a control character, or not UTF-8. Also a file
  that is there and `unreadable` (broken, or with the `schema` of a newer program):
  it is replaced or removed only with the `expect` of its `read`.
- `failed`: the file could not be written or removed.

The text comes from a person. A program that hands it to an AI passes it on as what
it is, the wish of that person about models, and nothing more.
