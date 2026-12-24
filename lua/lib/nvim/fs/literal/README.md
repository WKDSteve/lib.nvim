# `lib.nvim.fs.literal`

Paths that name what is on disk — a buffer name, a directory entry, the cwd, output
of git or rg. `$` is an ordinary character in such a name, but `vim.fs.normalize`
replaces `$NAME` with the variable's value, and `fnamemodify(":p")` does so in a path
that begins with `~`. A file called `$HOME.md` then turns into another file.

```lua
local literal = require("lib.nvim.fs.literal")

literal.normalize("notes/./$HOME.md")  --> "notes/$HOME.md"
literal.normalize("~$doc.docx")        --> "~$doc.docx"      -- nothing is expanded
literal.absolute("~/$HOME.md")         --> "/home/me/$HOME.md" -- only a leading "~/"
literal.home("~/x")                    --> "/home/me/x"
```

`normalize` expands nothing at all, `home` and `absolute` only a leading `~/`. What a
user typed goes through [`expand_path`](../../cross/fs/expand_path/README.md) instead:
once, after that it is a real name.

`cross.fs.to_absolute` and `normalize.normalize_path` take `{ literal = true }` for the
same purpose.
