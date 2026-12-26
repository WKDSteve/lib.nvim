# `lib.nvim.cross.fs.separators.normalize`

Rewrites every separator in `path` to the **current OS's** native form —
the opposite direction from `lib.nvim.cross.fs.separators.unify_slashes`,
which always forces `/` regardless of OS.

Detects Windows via `vim.uv.os_uname()`: checks `version` for a `"Windows"`
match first, falling back to `sysname` if `version` is absent. On a detected
Windows host, every `/` is rewritten to `\`. Elsewhere, every backslash is
rewritten to `/`, so a POSIX file name that contains a `\` (rare, but legal)
does not survive.

Raises an assertion error if `path` is not a string; it always returns a
string.

## Usage

```lua
local normalize = require("lib.nvim.cross.fs.separators.normalize")

normalize("a/b/c")     --> "a\\b\\c" on Windows, "a/b/c" elsewhere
normalize([[a\b\c]])   --> "a/b/c" on non-Windows
```

See also `lib.nvim.cross.fs.separators.unify_slashes` for the fixed,
OS-independent `\` → `/` direction, and `lib.nvim.cross.fs.separators.collapse_dots`
for segment-level `.`/`..` simplification.
