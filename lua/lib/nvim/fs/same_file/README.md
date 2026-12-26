# lib.nvim.fs.same_file

`same_file(a, b, path_a?, path_b?)` answers whether two `fs_stat` / `fs_lstat` results are those of one file: `true`, `false`, or `nil`
when it cannot be told (with the reason as a second value).

```lua
local same_file = require("lib.nvim.fs.same_file")
local same, why = same_file(vim.uv.fs_lstat(a), vim.uv.fs_lstat(b), a, b)
```

A Lua number holds a file number exactly only below 2^53. On Windows many are larger and arrive rounded, so `dev` and
`ino` alone can take two files for one. The paths are optional and must be the
ones the two results were read at, with no move in between:

| the two results | answer |
|---|---|
| one is missing, or a file number is missing or 0 | `nil` |
| `type`, `dev` or `ino` differ | `false` |
| equal `ino` below 2^53 | `true` |
| 2^53 or more: a creation time is missing | `nil` |
| 2^53 or more: the creation times differ | `false` |
| 2^53 or more: `size` or `mtime` differ | `nil` (the file may have been written in between) |
| 2^53 or more: all of them equal | the paths decide, below |

With everything equal the two can still be two files: of 200 pairs of files with the same content made one after the
other on one Windows machine, about 6 % agreed in number, size and all times; on a second one (NTFS, 1,000 pairs of
the same size, five runs) 14 to 16 %, and 18 to 20 % had the same number. The paths are resolved with
`fs_realpath` (of a link: its folder, then its name as given):

| rounded number, all equal | answer |
|---|---|
| a path is missing, or cannot be resolved | `nil` |
| the resolved paths are equal | `true` |
| they differ, on Windows, both on a local drive (`X:`), `nlink` 1 on both, not only in case | `false` |
| they differ, anything else | `nil` |

A network share reports `nlink` 1 also for a hard link and has several paths, Linux and WSL have bind mounts and
drives mounted twice, macOS may keep the case as typed. The name of a link with `~`, or with a dot or blank at its
end, may be another spelling: `nil`.

`ctime` and `nlink` are not compared: a rename and a hard link change them.

Read both results the same way (both with `stat`, or both with `lstat`): mixed, a link gives `false` because the
types differ.

## What it cannot tell

Above 2^53 the answer `false` for differing creation times, and both answers from the paths, hold only for what was
read together. Only the exact file number would tell, which `fs_stat` does not give.

It is not for a result kept from before a move. Read both results with no move of the file in between: on NTFS a
moved file takes the creation time of a file that had the target name seconds before, so "the creation times differ,
therefore `false`" proves nothing across a move.

## What a caller does with `nil`

- Before it overwrites or replaces the target: treat it as **another** file.
- Before it deletes the source: treat it as **the same** file.

A caller that has both paths and only wants to know whether one is the other's name in other upper and lower case asks
`lib.nvim.cross.fs.mutate`'s `is_respelling`, which also looks into the folder.
