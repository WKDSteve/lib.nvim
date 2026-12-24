# `lib.nvim.fs.quarantine`

Keep the bytes of a broken state file next to it, without ever losing an older
backup: `<path>.corrupt`, then `.corrupt.2`, `.3`, …

```lua
local quarantine = require("lib.nvim.fs.quarantine")

local backup_path, ok, err = quarantine(path, bytes)
if ok then
  -- the bytes are safe in backup_path: a fresh file may replace path
else
  -- keep the original; report err
end
```

`quarantine(path, content, opts?)`

| Argument | Meaning |
|---|---|
| `path` | the broken file; the backups are named after it |
| `content` | its bytes, read in binary mode |
| `opts.max_copies` | highest number of backup names per file (default 100) |

Returns `backup_path, ok, err`. On a failure `backup_path` is the file that could
not be written, or `nil` when none was tried (bad arguments, every name taken).
It never raises.

- **Copy, not move.** `path` is never read, written, renamed or removed (only its
  mode is looked up). Replace it only after `ok` is `true`.
- **No more open than the original.** Group and others get at most what `path`
  gives them: the bytes of a `0600` file do not end up in a `0644` backup.
- **Never overwrites.** Each backup is made with an exclusive open
  (`lib.nvim.fs.create_exclusive`), so two instances cannot take the same name.
  Nothing is renamed, so the platform's rename-over-existing rules do not matter.
- **Same bytes, one copy.** A backup that already holds them is returned.
- **Folders and links** on a backup name are skipped, never read or written
  through.
- **Bounded.** When all `max_copies` names hold other data the call fails;
  nothing is deleted to make room.
- **On the disk.** A new backup is flushed before `ok` is `true`, so a power cut
  cannot leave the replaced original next to an empty backup.
- **No half backup.** A failed or short write, flush or close removes the file
  again.

`lib.nvim.cache.disk` uses it for a cache file it cannot decode.
