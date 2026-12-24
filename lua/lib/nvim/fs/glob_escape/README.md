# `lib.nvim.fs.glob_escape`

A directory path as a glob pattern that matches exactly that directory.

```lua
local glob_escape = require("lib.nvim.fs.glob_escape")

local files = vim.fn.globpath(glob_escape(root), "**/*.lua", false, true)
local same = vim.fn.glob(glob_escape(root) .. "/**/*.lua", false, true)
```

## The problem

`glob` and `globpath` read a folder name as pattern syntax. A project in
`app [old]` globs to an **empty list** without an error, one in `a*b` also
finds the files of its neighbours, and `{a,b}` raises `E220` in `globpath`,
which splits its first argument at every comma.

## The fix

[`globbable`](../globbable/README.md) first (the `~` of a Windows short name),
then, outside Windows, a backslash in front of each of
`` \ [ ] * ? { } , $ ` ``, and in front of a `%`, `#` or `<` that the path begins
with (the current or alternate file for `glob`).

- The path is taken literally: `$HOME/x` is a folder called `$HOME`. Expand
  variables before. A leading `~/` is left alone, as `globbable` does.
- A non-string or empty input returns `""`.

## A pattern, not a path

The result is for `glob`/`globpath` only. `uv.fs_scandir`, `uv.fs_stat` or
`readdir` find nothing under an escaped name, and a prefix taken from its
length does not fit the results. Keep the root itself for those; where one
value has to serve as both, use `globbable`.

## Windows

The backslash is the path separator there, so the escaped form would name
another folder. A class of one character works instead: `[` becomes `[[]`, `$`
becomes `[$]`, and the backtick and a leading `%` or `#` are written the same
way. `%NAME%` is not expanded by `glob` or `globpath`, so a `%` further on
stays. `*` and `?` cannot occur in a name on Windows.

`{`, `}` and `,` have no spelling that both functions read as the character:

- `globpath` splits its first argument at a `,`, in a class too.
- `{a,b}` is a plain name for `glob`, except in a folder whose name also holds
  one of the characters above: a part of the path with a class is read as a pattern.

Use `uv.fs_scandir` / `lib.nvim.fs.collect_recursive` where any name must work.
