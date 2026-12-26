# `lib.nvim.fs.trash`

Cross-platform "send to trash/recycle bin" — not a permanent delete. Dispatches
to the OS-native mechanism: PowerShell + `Microsoft.VisualBasic.FileIO
.FileSystem` on native Windows, Finder via `osascript` on macOS, and
`gio trash` / `trash-put` on Linux (and WSL, when available). Reuses
`lib.nvim.cross.run` / `lib.nvim.cross.platform.*` rather than spawning
processes directly.

## Usage

```lua
local trash = require("lib.nvim.fs.trash")

-- Async
trash.trash("/tmp/some_file.txt", function(ok, err)
  if not ok then
    vim.notify("trash failed: " .. tostring(err), vim.log.levels.ERROR)
  end
end)

-- Blocking
local ok, err = trash.trash_blocking("/tmp/some_dir")
```

## Windows: no trash, no delete

Windows deletes for good, and calls it a success, where there is no Recycle Bin (a
network drive with a letter, a USB stick, a bin that is switched off or smaller than
the item). Here the item stays where it is, `ok` is `false`, and the third value says
so in a field of its own:

```lua
trash.trash(path, function(ok, err, result)
  if result and result.no_trash then
    -- still there: "put back", "unsure" or "full". Only now ask whether it may go for good
  elseif not ok then
    vim.notify("trash failed: " .. tostring(err), vim.log.levels.ERROR)
  end
end)
```

A caller that knows only `ok` and `err` reports a failure, with the reason in `err`.
How it is found out, and what to do after a yes:
[`fs.trash.recycle_bin`](recycle_bin/README.md). In WSL `fs.trash` uses the Linux
trash, which refuses what it cannot take; for the Recycle Bin of a file below
`/mnt/<drive>` call `recycle_bin.send`.

## Returns

| Function                    | Returns                  | Meaning                                   |
|------------------------------|---------------------------|--------------------------------------------|
| `M.trash(path, cb)`           | —, calls `cb(ok, err, result)` | Async send-to-trash; `result` on Windows |
| `M.trash_blocking(path)`      | `boolean, string\|nil, result\|nil` | Synchronous send-to-trash. Neovim stands still meanwhile: on Windows about 20 s for a folder of 50 000 files |
| `M.trash_many(paths, cb)`     | —, calls `cb(results)`    | Several, async; on Windows with one program. One `{ ok, err?, no_trash?, path? }` per path |
| `M.identity(path)`            | table\|nil                | What lies there, to be compared later      |
| `M.for_good(path, no_trash, identity, cb)` | —, calls `cb(result)` | Delete what has no trash, after a yes; only when it still is what the question was about |
| `M.is_same(path, identity)`   | `boolean`                 | Whether it is still that: ask before deleting what a question was about. Where the file number is rounded (Windows) nothing about the item may have changed, also not the content of a folder |

## Restore

`restore_blocking(path)` / `restore(path, cb)` put the newest trashed copy of
`path` (its original, absolute path) back. They never overwrite: an existing
`path` is an error, as is a vanished parent directory.

- **Windows:** reads the recycle bin through `Shell.Application` and the
  canonical property names (`System.Recycle.DeletedFrom`,
  `System.Recycle.DateDeleted`), so it does not depend on the system language
  (the localized "Restore"/"Wiederherstellen" verb and column headers are never
  used). The `$R` payload is moved back and the `$I` metadata twin removed.
- **Linux:** the XDG trash (`info/*.trashinfo` `Path=` + `files/`). Entries the
  fallback below wrote have no `.trashinfo` and cannot be restored.
- **macOS:** `unsupported platform` (no scriptable restore).

## Limitation of the Linux fallback

When neither `gio` nor `trash-put` is available, `path` is moved into
`$XDG_DATA_HOME/Trash/files` (or `~/.local/share/Trash/files`) directly via
`fs_rename`, under a free name (`x.2.txt` when `x.txt` is already in the
trash). This fallback does **not** write the accompanying `.trashinfo`
metadata that real trash implementations use, so "restore from trash" UIs may
not show the original path. This is an accepted limitation of the fallback
path only — install `gio` (part of `glib2`/GNOME) or `trash-cli` for full
fidelity.
