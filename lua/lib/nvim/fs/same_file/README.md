# lib.nvim.fs.same_file

`same_file(a, b)` answers whether two `fs_stat` / `fs_lstat` results are those of one file: `true`, `false`, or `nil`
when it cannot be told (with the reason as a second value).

```lua
local same_file = require("lib.nvim.fs.same_file")
local same, why = same_file(vim.uv.fs_lstat(a), vim.uv.fs_lstat(b))
```

A Lua number holds a file number exactly only below 2^53. On Windows many are larger and arrive rounded, so `dev` and
`ino` alone can take two files for one. The rule is the same on every system:

| the two results | answer |
|---|---|
| one is missing, or a file number is missing or 0 | `nil` |
| `type`, `dev` or `ino` differ | `false` |
| equal `ino` below 2^53 | `true` |
| 2^53 or more: a creation time is missing | `nil` |
| 2^53 or more: the creation times differ | `false` |
| 2^53 or more: `size` or `mtime` differ | `nil` (the file may have been written in between) |
| 2^53 or more: all of them equal | `true` |

`ctime` and `nlink` are not compared: a rename and a hard link change them.

## What it cannot tell

Above 2^53 two different files with the same rounded number, creation time, size and modification time count as one
(copies that keep the times; NTFS also gives a file created again under the same name within 15 seconds the old
creation time). Only the exact file number would tell, which `fs_stat` does not give.

It is not for a result kept from before a move. Read both results with no move of the file in between: on NTFS a
moved file takes the creation time of a file that had the target name seconds before, so "the creation times differ,
therefore `false`" proves nothing across a move.

## What a caller does with `nil`

- Before it overwrites or replaces the target: treat it as **another** file.
- Before it deletes the source: treat it as **the same** file.

A caller that has both paths and only wants to know whether one is the other's name in other upper and lower case asks
`lib.nvim.cross.fs.mutate`'s `is_respelling`, which also looks into the folder.
