# `lib.nvim.fs.complete_path`

Completion candidates for a path as typed on the command line.

```lua
local complete_path = require("lib.nvim.fs.complete_path")

complete_path("src/ma")         -- { "src/main.lua", "src/map/" }
complete_path("~/no", "dir")    -- { "~/notes/" }: directories only
```

Use it for the `complete` of a command or of a composer type instead of
`vim.fn.getcompletion(lead, "file")` or `vim.fn.glob(lead .. "*")`. Those two
read the lead as a wildcard pattern; here the names come from the directory
listing and are compared as plain text, so every name is taken literally. The
composer's `PATH`, `DIR` and `FILE` complete through this function.

## As with `getcompletion`

- Sorted; a directory ends in a separator; a link to nowhere is left out.
- Dot names only for a lead whose last part starts with a dot.
- Letter case counts unless 'fileignorecase' or 'wildignorecase' is set, or on
  Windows.
- `my\ dir` finds `my dir` outside Windows (unless a name with that backslash
  exists). The candidates themselves are not escaped.

## The start of the lead

`~`, `$NAME`, `${NAME}` and `%NAME%` are resolved by
[`expand_path`](../../cross/fs). `~` and a [named root](../roots/README.md) stay
in the candidates as typed, any other variable comes back expanded.

## Not a pattern

`*.txt` completes only a name that starts with `*.txt`. A NUL byte in the lead, or
a directory that cannot be listed, gives `{}`; the function does not raise.
