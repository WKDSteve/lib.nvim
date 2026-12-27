# `lib.nvim.store.project`

Persistent state keyed by **project**, so reopening the same project on the
same machine finds the same state again. The key is a hash of the project
root's absolute path, so it does not carry over to a machine (or checkout)
where that path differs. This is what [`lib.nvim.cache.disk`](../../cache/README.md) does not
provide: it persists JSON by a caller-chosen `namespace`, with no notion of
"which project is this for".

Combines two existing primitives, adding nothing but the root-resolution
step between them:

- [`lib.nvim.fs.project_key`](../../fs/project_key/README.md) — git root of
  the given/current path (falls back to the path itself when not in a
  work-tree), normalized. Used instead of calling `lib.nvim.git.repo_root`
  directly: it already implements "git root, else the given path" with a
  cached, marker-based lookup (no `git` subprocess per call).
- [`lib.nvim.cache.disk`](../../cache/README.md) — namespaced JSON
  persistence with TTL, `pcall`-guarded read/write.

## Usage

```lua
local store = require("lib.nvim.store.project")

store.save("cascade/anchors", { version = 1, files = { ... } })

local data, err = store.load("cascade/anchors")
-- data is nil if missing, unreadable, or (with ttl_seconds) expired;
-- err is set only when a file exists but could not be read or decoded

store.clear("cascade/anchors")

store.root()   -- the resolved, normalized project root backing the above
store.stats("cascade/anchors")
```

## Options

| Field         | Type     | Default                                            | Meaning                                                   |
| ------------- | -------- | --------------------------------------------------- | ----------------------------------------------------------- |
| `path`        | `string` | cwd                                                 | Path to resolve the project root from — affects **which** project's storage is used, not what's stored |
| `dir`         | `string` | `stdpath("cache") .. "/lib.nvim/store/project"`     | Parent storage directory; each project gets one subdirectory under it |
| `ttl_seconds` | `integer`| –                                                   | `load` only: treat entries older than this as expired      |

## Returns

- `save(key, data, opts?)` → `boolean ok, string|nil err`
- `load(key, opts?)` → `any|nil data, string|nil err` (`data` is `nil` if missing/unreadable/expired; `err` is set only
  when a file exists but could not be read or decoded)
- `clear(key, opts?)` → `boolean ok`
- `root(opts?)` → `string`
- `stats(key, opts?)` → `{ exists, saved_at, age_seconds, size_bytes }`

## Notes

- The project's storage directory is a short hash of its normalized root
  path, not the path itself — keeps the on-disk tree flat regardless of
  where projects live, and avoids leaking directory structure into
  `stdpath("cache")`.
- Non-git projects still work: `project_key` falls back to the given/current
  path itself, so storage is stable across restarts as long as you open
  from the same directory.
- Git or not, the key is not portable across machines: it is derived from the
  absolute path, and the default `dir` lives under `stdpath("cache")`.
- `key` follows the same convention as `lib.nvim.cache.disk`'s `namespace` —
  a key containing `/` maps to a nested path, whose parent directories `save`
  creates.

## Migration candidates

Several plugins hand-roll project-keyed JSON persistence today. Each of these
could drop its own persistence code in favor of `store.project`
opportunistically, without behavior changes — none need to, this is a "when
convenient" simplification, not a required migration:

- `cmdlog.nvim` favorites — removes the hand-rolled Windows ENOENT/mkdir path
- `reposcope.nvim` metrics — removes raw `writefile`/`readfile`/`json.decode`
- `filetree.nvim` session state — already project-keyed, would become a
  thinner wrapper
- `gopath.nvim` truncated-path cache, `pickers.nvim` history
