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
`` \ [ ] * ? { } , $ ` ``.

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
another folder: the result is that of `globbable`, unchanged. `*` and `?`
cannot occur in a name on Windows; a folder with `[`, `{` or `,` in its name
is still read as a pattern. Use `uv.fs_scandir` /
`lib.nvim.fs.collect_recursive` where that matters.
