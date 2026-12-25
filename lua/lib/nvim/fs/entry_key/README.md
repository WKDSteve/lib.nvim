# `lib.nvim.fs.entry_key`

The key of a directory entry: its folder with every link resolved, its own name as it is. Two names of one entry have
one key.

```lua
local entry_key = require("lib.nvim.fs.entry_key")

-- /link is a link to /real, /real/ln.md one to /real/a.md
entry_key("/link/a.md")          --> "/real/a.md"
entry_key("/real/a.md")          --> "/real/a.md"
entry_key("/link/ln.md")         --> "/real/ln.md", not "/real/a.md"
entry_key([[c:\link\a.md]])      --> "C:/real/a.md"
entry_key("//server/share/x.md") --> unchanged, and nothing is looked at
```

## When to use it

Whenever a buffer name is compared with a path from somewhere else. Linux and macOS resolve the folder of a buffer name;
Windows keeps the link the file was opened through, in the buffer name and in `getcwd()`. A comparison that resolves only
the other side works on Linux and finds nothing on Windows.

| Question | Compare |
| -------- | ------- |
| is this buffer that entry? | `entry_key(name) == entry_key(path)` |
| is this buffer below that folder? | `entry_key(name)` with `normkey(folder) .. "/"` in front |

[`normkey`](../normkey/README.md) resolves the entry as well, so a file that is itself a link gets the key of the file it
leads to. That is right for "the same content", and wrong for an entry that is renamed, deleted, listed or marked.

Make the key **before** the entry is renamed or its folder is moved: afterwards the old folder may be gone, and what
cannot be looked up is resolved only as far as it exists.

## Many names at once

```lua
local folders = {}
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  local key = entry_key(vim.api.nvim_buf_get_name(buf), folders)
end
```

The second argument is a table of the caller: each folder is looked up once for as long as the caller keeps it. The
module keeps nothing. A link that is pointed elsewhere meanwhile is not noticed, so use one table per run, not one per
session.

## What comes back unchanged

- a path on another computer (`//server/…`, `\\server\…`, and every other name that begins with two separators): on
  Windows a look would connect to it. A link or a mapped drive that leads to one looks like a local path.
- a name with a scheme: `oil://…`, `term://…`. One letter before the colon is a drive.
- a relative name, the empty one included. `nil` answers `""`.
- outside Windows: a path with a backslash in its folder. It is part of the name there, and `normkey` would read it as a
  separator. One in the name of the entry stays.

## Letter case

The folder has the case that is on disk, the entry the one it was given. `A.md` and `a.md` have two keys on every system;
where they are one file (`lib.nvim.cross.platform.case_blind`), compare with
[`same_path`](../same_path/README.md)`(a, b)`, which looks nothing up either.
