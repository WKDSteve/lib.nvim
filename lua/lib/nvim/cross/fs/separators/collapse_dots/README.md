Lexically collapses `.` (drop) and `..` (pop the previous segment) plus
repeated separators in `path`, returning **forward-slash** form (it unifies
the input first via `lib.nvim.cross.fs.separators.unify_slashes`). Purely
textual — it never consults the filesystem, so it does not resolve symlinks
the way a real `realpath` would.

Implemented as a thin orchestrator over small pure helpers (`validate`,
`detect_root`, `split_segments`, `is_drive_prefix`, `collapse_segments`,
`join`), each independently testable.

Invariants:

- A leading `/` (POSIX root) is preserved; a `..` at the root is a no-op
  (dropped, not an error).
- A `C:`-style Windows drive prefix is preserved; a `..` immediately after
  it is likewise a no-op.
- A relative path may climb above its base — leading `..` segments are kept
  when there is no root to stop at.

```lua
local collapse_dots = require("lib.nvim.cross.fs.separators.collapse_dots")

collapse_dots("/a/../../b")   --> "/b"       -- never pops past POSIX root
collapse_dots("E:/../x")      --> "E:/x"     -- never pops past the drive
collapse_dots("../a/./b")     --> "../a/b"   -- relative climb preserved
collapse_dots([[.\sub\file]]) --> "sub/file" -- backslashes unified first
```

## Shares

On Windows a path that starts with two slashes (either kind) is on a share. The
server and the share are its root: they stay, and a `..` right after them is a no-op.
A device path keeps `//?/C:` or `//?/UNC/server/share` the same way. Everywhere else
`//x` is an ordinary path and becomes `/x`. `opts.win` decides instead of the system.

```lua
collapse_dots([[\\nas\share\a\..\b]], { win = true })    --> "//nas/share/b"
collapse_dots("//nas/share/../../b", { win = true })  --> "//nas/share/b"
collapse_dots("//nas/share/b", { win = false })       --> "/nas/share/b"
```
