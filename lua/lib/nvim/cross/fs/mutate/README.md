# `lib.nvim.cross.fs.mutate`

Injection-safe file mutation primitives built directly on libuv — no shell
involved, so they are safe to use with untrusted or user-controlled paths.

Every mutation is routed through `retry`, which re-attempts the operation when
libuv reports a transient sharing error (`EPERM`, `EACCES`, `EBUSY`).

## Why retry

On Windows those three codes are routinely returned for a file that is
perfectly deletable a few milliseconds later — an open directory watcher, the
search indexer, OneDrive, or an AV scanner still holds a handle on it. A single
immediate failure is not evidence that the operation is impossible.

On POSIX these errors mean what they say, so `defaults.attempts` is `1` there
and this module stays a plain passthrough.

## Usage

```lua
local mutate = require("lib.nvim.cross.fs.mutate")

local ok, err = mutate.rename_file(old, new)
if not ok then
  vim.notify("rename failed: " .. tostring(err), vim.log.levels.ERROR)
end
```

All primitives return libuv-style `(ok, err)` and take an optional
`RetryOpts` as their last argument.

### Copying

`copy_file(src, dst)` makes the copy beside `dst` (`<dst>.copy-tmp.<pid>.<hrtime>`) with the copy of the system
(`uv.fs_copyfile`, so a large file is not read into the memory) and renames it once it is complete. A full disk, a
source that cannot be read to its end or a killed editor leave the file that was there; where there was none, there is
none. Only a killed editor leaves the temp file.

| Case | What happens |
| --- | --- |
| mode | that of `src`, as with `uv.fs_copyfile` |
| time stamps | as the system's copy does it: new on Linux, those of `src` on Windows and macOS |
| `dst` is a link | it stays one, and the file it leads to is replaced; when nothing is there yet, it is created |
| `dst` has several hard links, its folder takes no new file, the rename is refused | written in place, with a copy of the old content on the disk until it is done |
| `dst` is write-protected | refused (`EACCES`) |
| `src` and `dst` are one file, also through a link or a hard link | refused (`EINVAL`) |
| `dst` is a folder, a device or a pipe | refused (`EISDIR`, `EINVAL`) |

The rules are those of `lib.nvim.fs.write.atomic`. Errors begin with libuv's code (`ENOSPC: …`). There
has to be room for both files.

### Not replacing anything

`copy_file` and `rename_file` replace a file that is there. With `excl` they fail with `EEXIST` instead and change
nothing, also for a link that points to nothing:

```lua
local ok, err = mutate.rename_file(old, new, { excl = true })
```

A file that turns up between looking and writing is not lost: the new name is given with a hard link, which never
replaces anything. Where there are none (FAT, some network shares) an empty file, or for a folder an empty folder, made
exclusively takes the name first, and the rename replaces that; only what somebody writes into this very file in the
instant before the rename would be lost.

`rename_file` from `Foo.txt` to `foo.txt` works with `excl` where the file system ignores case: the target that is there
is the file itself. `mutate.is_respelling(src, dst)` answers that question alone. It is true only when both names are one
file and the folder lists one entry of that name, so two hard links `Foo` and `foo` under Linux stay two files. An older lib.nvim ignores `excl`; `mutate.has_excl` tells.

### Links

```lua
mutate.symlink(target, link_path, is_dir)   -- files AND directories
mutate.hardlink(target, link_path)          -- files only
```

`symlink`'s `is_dir` flag matters on Windows only (`uv_fs_symlink`'s `dir`
flag; POSIX ignores it) — pass whether `target` is a directory. `target` is
stored in the link verbatim, so pass an absolute path unless a
location-relative link is actually intended. Neither call requires `target`
to exist first (a dangling symlink is valid); `hardlink` will fail at the
libuv level if it doesn't, since a hard link needs a real inode to point at.

### Releasing your own handles

A retry does not help if *your* process is the one holding the path open. Use
`on_retry` to drop those handles between attempts:

```lua
mutate.rename_file(old, new, {
  on_retry = function(attempt, err)
    require("lib.nvim.neotree.watch").release({ old })
  end,
})
```

### Tuning

```lua
mutate.delete_file(path, { attempts = 5, backoff_ms = 100 })

-- Or globally, e.g. on a network share:
mutate.defaults.attempts = 5
```

Backoff escalates per attempt (`50ms`, `100ms`, `200ms`, …): a watcher close
settles far faster than an AV scan, so a flat delay would be either wastefully
long for the common case or too short for the rare one.

## Notes

- The wait uses `vim.wait`, not `uv.sleep`. The delay is only useful if the
  event loop keeps running, since that is what lets pending libuv handle-close
  callbacks complete and release the handle that caused the failure.
- `mkdir_p` goes through `retry` for a uniform signature only. `vim.fn.mkdir`
  raises a Vim error (`Vim:E739: …`) carrying no libuv code, so the transient
  check never matches and it does not in practice retry.
- `mkdir_p` survives other processes making the same folder chain at once:
  an E739 "file already exists" is fine when the folder is there afterwards,
  and a race lost on a parent (or several in a row, on deeper links each
  time) is tried again as long as the chain grew, at most once per path link.
  A file in the way, or no new link since the last try, is still an error.
- `rmdir(path, opts?)` removes an *empty* directory, with the same
  Windows-retry behavior as every other primitive here — the counterpart to
  `mkdir_p` for callers (e.g. `lib.nvim.checkpoint`) that need to clean up a
  directory they created, not just the files in it.
