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
- `my\ dir` finds `my dir` (outside Windows unless a name with that backslash
  exists). The candidates themselves are not escaped; escaped by the caller and
  typed again, they go on.

## The start of the lead

`~`, `$NAME`, `${NAME}` and `%NAME%` are resolved by
[`expand_path`](../../cross/fs). `~` and a [named root](../roots/README.md) stay
in the candidates as typed, any other variable comes back expanded. An entry of the
current directory that is itself called `$NAME` or `~` is offered as `./$NAME`.

The composer's `PATH`, `DIR` and `FILE` read the finished argument by the same rules:
a candidate is the file it was offered for, and in `/dir/$NAME/new.txt` a folder really
called `$NAME` comes before the variable.

## Windows

- Both `/` and `\` separate. The separator typed last ends the directories.
- `C:` offers `C:/` and what is in the current directory of drive C, `C:x` goes
  on from that directory, never from the root.
- `\ ` is first read as an escaped blank, and only if that completes to nothing
  as a separator before a name that starts with a blank.

These rules live in `complete_path/core.lua`, which is handed the system and the
directory reader, so `TESTS/complete_path_windows_spec.lua` checks them anywhere.

## Not a pattern

`*.txt` completes only a name that starts with `*.txt`. A NUL byte in the lead, or
a directory that cannot be listed, gives `{}`; the function does not raise.
