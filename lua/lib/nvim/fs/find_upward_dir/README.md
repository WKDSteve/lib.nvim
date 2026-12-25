# `lib.nvim.fs.find_upward_dir`

Walk upward from a starting directory and return the nearest ancestor holding
one of a set of marker names.

Markers may be plain basenames (`.git`, `package.json`) or shell-style globs
(`*.rockspec`, using `*`/`?`). Plain names cost one `stat` each per directory;
only a set with a glob in it lists the directories (see `matcher.lua`).

It does not use `vim.fs.find`, which expands `$NAME` in a path: a project below a
directory of that name got the root of another one.

This is the uncached primitive underneath
[`lib.nvim.fs.find_root`](../find_root/README.md), which adds LRU caching,
`skip_dirs`/`max_depth` bounding, and chain-caching on top. Reach for
`find_root` unless you specifically need an uncached, one-off upward search.

## Usage

```lua
local find_upward_dir = require("lib.nvim.fs.find_upward_dir")

find_upward_dir({ ".git" }, "/repo/src")                 --> "/repo"
find_upward_dir({ "*.rockspec" }, "/repo/src")            --> nearest ancestor with a *.rockspec file, or nil
find_upward_dir({ ".git" }, "/repo/src", { stop = "/" })  --> gives up at "/" (exclusive; "/" itself isn't searched)
```

A directory that is slow to list for a glob holds the caller up for 200 ms at
most. Until its listing has arrived in the background it counts as one without a
glob marker, so the result can be `nil` or an ancestor further up. To tell such a
guess from an answer, pass a walk:

```lua
local walk = require("lib.nvim.fs.find_upward_dir.matcher").walk()
local root = find_upward_dir({ "*.rockspec" }, "/repo/src", { walk = walk })
if walk.incomplete then
  -- a slow directory has not answered yet: ask again later, do not cache `root`
end
```

The listing of a slow directory is kept and counts as current for 30 s, so a
marker added meanwhile can go unseen that long. `matcher.forget()` drops it.

Returns `nil` when no ancestor matches before `opts.stop` (or the filesystem
root) is reached. On Windows a walk in a network path ends at the share:
`//server` and the root of the current drive are not asked.
