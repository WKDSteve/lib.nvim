# `lib.nvim.fs.may_replace`

Ask before a whole state file is rewritten: may the old one go without losing
data?

```lua
local may_replace = require("lib.nvim.fs.may_replace")

local safe, backup, err = may_replace(path, function(raw)
  return type(require("lib.nvim.json").decode(raw)) == "table"
end)
if safe then
  -- write the fresh file; `backup` names the copy of a broken one
else
  -- keep the file; report err
end
```

`may_replace(path, decodes)` returns `safe, backup, err` and never raises.

| File at `path` | Answer |
|---|---|
| missing | yes |
| empty | yes |
| `decodes` returns `true` | yes |
| anything else in it | copied with [`lib.nvim.fs.quarantine`](../quarantine/README.md), then yes with `backup` |
| the copy cannot be made | no |
| cannot be looked up, opened or read; short read | no |
| a folder, a device, a link that leads nowhere | no |
| `decodes` raises | no |

- **`decodes` mirrors the reader.** It gets the bytes as they are, BOM included.
  Strip a BOM in it only when the code that loads the file does: otherwise a
  file the loader rejects would be overwritten without a copy.
- **`true`, not truthy.** Any other answer means "broken", which costs a copy.
- **It judges the file as it is now.** When your own load could not read the
  file, remember that: it may be readable at the time of the save, and memory
  does not hold what is in it.
- **Not a lock.** Another process can change the file between this answer and the
  write; see [`lib.nvim.fs.with_lock`](../with_lock/README.md).
