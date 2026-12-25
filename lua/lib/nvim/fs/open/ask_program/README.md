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

`ask_program(path, open, warn?, opts?)` calls `open` at once unless
[`is_program.path`](../is_program/README.md) says the system would run the file.
Then it asks through [`ui.dialog`](../../../ui/dialog/README.md)`.yesno`: the
question shows the full path (and what a symlink leads to), starts on "No" and
ignores keys typed before it was there.

A path on another computer ([`foreign_host`](../../foreign_host/README.md)) is
asked about before anything looks at it, with the name of the computer: on
Windows the look alone signs in there. If it turns out to be a program, the
question above follows. The computers the user works on are not asked about.

| Option | Meaning |
| --- | --- |
| `own` | paths on the computers the user works on; default: the current file and the working directory. One that is not clearly named never counts |
| `host_asked` | `true`: the user has already said yes to the computer of this very path. For a caller that looks at the path itself, and so has to ask first: nobody is asked twice |

| Return | Meaning |
| --- | --- |
| what `open` returned | nothing to ask |
| `nil` | the question is on screen; `open` is called after a yes |
| `false` | no user interface: not opened, `warn` got the message |

A web address is passed through; a `file:` address of another computer is asked
about.
