# `lib.nvim.fs.latest_file`

The newest file of some folders, by default only images, optionally only a
recent one.

```lua
local found, err, too_old = require("lib.nvim.fs.latest_file").find(
  { "~/Pictures/Screenshots" },
  { max_age_s = 300 }
)
-- found = { path, age_s, mtime }; without one, err says why and `too_old`
-- holds the newest file when it merely is older than max_age_s (so the caller can ask).
```

A folder is taken as it is named, only a leading `~/` is expanded. Put a setting
that may hold `$HOME` through `lib.nvim.cross.fs.expand_path` first.

`opts.exts` selects other extensions, `opts.now` fixes the clock for specs.
