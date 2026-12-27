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

for name, kind in literal.dir("notes/$HOME", { depth = 2 }) do end
```

## `dir(path, opts)`

`vim.fs.dir` normalizes its path with expansion on, so a folder called `$NAME` (with that
variable set) or `~` lists a different folder. `literal.dir` takes the same arguments
(`depth`, `skip`, `follow`) and returns the same iterator: `name, type`, below the first
level `name` relative to `path`, breadth first, nothing for a folder that cannot be listed.
It reads `path` through `normalize` and does not call `vim.fs.dir`, so the options work the
same on every supported Neovim.

Where it differs:

- `$NAME` and a leading `~` in `path` stay as they are. Pass a typed path through
  `expand_path` first.
- A UNC root keeps both leading slashes below the first level too (`vim.fs.joinpath`
  leaves one, which names another place).

As with `vim.fs.dir`, `follow = true` has no guard against a link to an ancestor: `depth` is
the only bound. For a walk that enters each folder once, use
[`collect_recursive`](../collect_recursive/README.md) with `follow = true`.

## The other functions

`normalize` expands nothing at all, `home` and `absolute` only a leading `~/`. What a
user typed goes through [`expand_path`](../../cross/fs/expand_path/README.md) instead:
once, after that it is a real name.

`cross.fs.to_absolute` and `normalize.normalize_path` take `{ literal = true }` for the
same purpose.
