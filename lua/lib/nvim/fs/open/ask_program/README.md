# `lib.nvim.fs.open.ask_program`

Asks before the system's handler runs a program that the text of a buffer names.
For a plugin that opens paths from a document; a file the user picked needs no
question.

```lua
local ask_program = require("lib.nvim.fs.open.ask_program")

local ok = ask_program(path, function()
  return require("lib.nvim.cross.open_default")(path)
end, notify.warn)
```

`ask_program(path, open, warn?)` calls `open` at once unless
[`is_program.path`](../is_program/README.md) says the system would run the file.
Then it asks through [`ui.dialog`](../../../ui/dialog/README.md)`.yesno`: the
question shows the full path (and what a symlink leads to), starts on "No" and
ignores keys typed before it was there.

| Return | Meaning |
| --- | --- |
| what `open` returned | nothing to ask |
| `nil` | the question is on screen; `open` is called after a yes |
| `false` | no user interface: not opened, `warn` got the message |

A web address is passed through.
