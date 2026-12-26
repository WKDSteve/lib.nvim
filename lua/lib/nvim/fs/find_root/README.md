# `lib.nvim.fs.find_root`

Cached, marker-based project-root finder.

Given a file (or directory) path, it walks upward to the nearest ancestor that
contains any of the configured marker names (default `.git`) and returns that
ancestor directory. Results are cached **per directory** in an LRU cache — every
file in a directory shares the same root, so a session that opens many files
across a project computes each directory's root at most once.

Built on [`find_upward_dir`](../find_upward_dir/init.lua) +
[`lib.lua.memo.lru`](../../../lua/memo/lru.lua).

## Usage

```lua
local find_root = require("lib.nvim.fs.find_root")

-- Factory: build a finder (default markers { ".git" }, LRU capacity 256).
local finder = find_root({ markers = { ".git" } })

finder.find("/repo/src/a.lua")  --> "/repo"   (nearest ancestor holding .git)
finder.find("/tmp/loose.txt")   --> nil       (no marker found)
finder.clear()                  -- drop all cached lookups
```

## Glob markers

Markers are basenames, and may use `*` / `?` wildcards. That covers the
ecosystems whose root marker has no fixed name:

```lua
local finder = find_root({
  markers = { ".git", "package.json", "Cargo.toml", "*.rockspec", "*.cabal" },
})
```

Plain (glob-free) marker sets cost one query per name and directory (`stat`, with
`cache_chain` `lstat`); only a set containing a glob lists the directories.

A large directory on a network path can take seconds to list. `find` waits 200 ms
per lookup for listings, all directories together, and then answers without the
missing ones: `nil`, or a root further up. A plain name in the same set is still
found there. Such an answer is not cached, the listing goes on in the background,
and a later `find` gives the real root.

A caller that keeps the root (pins it, starts a server in it) has to know that it
is a guess. It passes a walk:

```lua
local walk = require("lib.nvim.fs.find_upward_dir.matcher").walk()
local root = finder.find(path, walk)
if walk.incomplete then
  -- a slow directory has not answered yet: do not keep `root`, ask again later
end
```

The listing of a slow directory (50 ms or more) is kept, and counts as current for
30 s: a marker added meanwhile is not seen before that, unless `clear()` is called.
An older one still answers at once, while a new one is fetched in the background.
At most two listings run at a time; a directory whose turn has not come is unknown,
like one that has not answered.

## Chain caching

By default only the *queried* directory is cached. With `cache_chain = true`
the upward walk is done in this module and **every directory passed on the
way** is cached with the resolved root:

```lua
local finder = find_root({ markers = { ".git" }, cache_chain = true })

finder.find("/repo/a/b/c/x.lua")  --> "/repo"  (walks and caches a, b, c, repo)
finder.find("/repo/a/y.lua")      --> "/repo"  (cache hit, no walk)
```

A cache hit still asks the disk once: whether the given path is a folder or a
file.

With `cache_chain` a marker is an entry of the folder: a link counts whether or
not its target exists, a name with a separator in it (`a/b`) matches nothing,
and a folder that cannot be read holds none. The walk without `cache_chain` asks
with `stat`, which follows a link and takes `a/b` as a path.

Upper and lower case count as the file system says, with and without
`cache_chain`: on Windows and macOS the marker `.git` is also met by `.GIT`.

Worth it when many files across one deep tree are resolved in a session; the
plain mode stays cheaper for scattered one-off lookups. Because a chain
inserts several entries per walk, the default LRU capacity rises to 512 in
this mode.

## Bounding the walk

Two optional bounds keep the walk from producing an unwanted root.

`skip_dirs` names directories that can never *hold* a root:

```lua
local finder = find_root({
  markers   = { ".git", "package.json" },
  skip_dirs = { "node_modules" },
})

finder.find("/repo/node_modules/pkg/lib/x.js")  --> "/repo"
```

Without it the answer would be `/repo/node_modules/pkg` — that directory does
have a `package.json`, but it is a dependency, not the project. The walk
restarts at the parent of the **topmost** occurrence in the path, so nested
vendor trees (`a/node_modules/b/node_modules/c`) resolve to the outer project
in one step. It is pure string work — no filesystem access — and the result is
still cached under the directory that was queried.

On Windows a walk in a network path ends at the share (`//server/share`): the
server and the root of the current drive are not asked, with or without
`cache_chain`. A share whose own name is in `skip_dirs` holds no root.

`max_depth` limits how far the walk may climb (`0` searches only the queried
directory), which keeps a stray path from walking to the filesystem root — or
across a slow network mount — before giving up:

```lua
local finder = find_root({ markers = { ".git" }, max_depth = 6 })
```

## Options — `Lib.Fs.FindRoot.Opts`

| Field         | Type        | Default        | Meaning                                                            |
|---------------|-------------|----------------|--------------------------------------------------------------------|
| `markers`     | `string[]`  | `{ ".git" }`   | Marker file/folder names identifying a root; `*`/`?` globs allowed. |
| `capacity`    | `integer`   | `256` / `512`  | LRU capacity, keyed per directory. `512` when `cache_chain` is set. |
| `cache`       | `boolean`   | `true`         | Enable the per-directory LRU cache.                                 |
| `cache_chain` | `boolean`   | `false`        | Cache every directory on the way up, not just the queried one.      |
| `skip_dirs`   | `string[]`  | none           | Basenames that can never hold a root; the walk starts above the topmost one. |
| `max_depth`   | `integer`   | unbounded      | Maximum levels to climb; `0` = the queried directory only.          |

## Returns — `Lib.Fs.FindRoot`

| Field   | Type                             | Meaning                                          |
|---------|----------------------------------|--------------------------------------------------|
| `find`  | `fun(path: string, walk?): string?` | Nearest ancestor dir containing a marker, or nil.|
| `clear` | `fun()`                          | Drop all cached lookups (e.g. after adding a marker).|

Negative results (no root found) are cached too, so repeated misses on the same
directory stay cheap.
