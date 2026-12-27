# `lib.nvim.fs.scan_cached`

Recursively scan one root directory, memoized **in-memory** with a TTL — the
session-lifetime counterpart to
[`lib.nvim.fs.scan_roots`](../scan_roots/README.md) (which persists to disk
across restarts). Built for repeated audit/report-style scans of the same
root within a single Neovim session — e.g. re-running a report with a
different filter — where a few seconds of staleness is fine and a fresh walk
on every call is not.

Built on [`lib.nvim.fs.collect_recursive`](../collect_recursive/README.md)
(the actual walk) and [`lib.nvim.cache.memory`](../../cache/README.md) (the
TTL cache); neither is duplicated here.

## Usage

```lua
local scan_cached = require("lib.nvim.fs.scan_cached")

local files = scan_cached.scan("/repo/lua", { ttl_seconds = 5 })

-- within 5s, a repeat call reuses the cached list instead of rescanning:
local same = scan_cached.scan("/repo/lua", { ttl_seconds = 5 })

-- force a rescan on demand:
local fresh = scan_cached.scan("/repo/lua", { ttl_seconds = 5, refresh = true })

-- only .lua files (the predicate drops the other files):
local lua_files = scan_cached.scan("/repo/lua", {
  ignore = function(abs_path, is_dir)
    return not is_dir and abs_path:sub(-4) ~= ".lua"
  end,
})

-- non-blocking counterpart: same options, walks async on a cache miss
-- instead of stalling the main loop on a large root; a cache hit still
-- calls on_done (vim.schedule-dispatched either way).
scan_cached.scan_async("/repo/lua", { ttl_seconds = 5 }, function(files)
  -- ...
end)
```

## Options

| Field         | Type       | Default   | Meaning                                                  |
| ------------- | ---------- | --------- | --------------------------------------------------------- |
| `kind`        | `string`   | `"files"` | `"files"`, `"dirs"` or `"all"` — forwarded to `collect_recursive` |
| `ignore`      | `function` | –         | `(abs_path, is_dir) -> boolean`, forwarded to `collect_recursive` |
| `ttl_seconds` | `integer`  | `5`       | Cache freshness window                                    |
| `refresh`     | `boolean`  | `false`   | Force a rescan, bypassing (and refreshing) the cache       |

## Returns

A flat `string[]` of absolute paths under `root`, plus `errors`:
`collect_recursive`'s list of directories that could not be read, or `nil`.
A walk that reported any error is returned as-is but **not cached** — a root
that is momentarily unavailable would otherwise answer "no files here" for
the whole TTL.

## `scan_async(root, opts?, on_done)`

Non-blocking counterpart to `scan`. Same TTL/`refresh` semantics and cache
key; a cache miss walks via
[`collect_recursive.collect_async`](../collect_recursive/README.md#collect_asyncroot-opts-on_done)
instead of the blocking walk. `on_done(paths, errors)` fires exactly once,
always `vim.schedule`-dispatched — on a cache hit too, so both paths behave
the same from a caller's perspective.

## Notes

* A relative root is cached per working directory.
* The cache key is root + `kind` + the `ignore` predicate — scanning the
  same root for `"files"` and `"dirs"`, or with and without a prune
  predicate, caches independently. The predicate is keyed by identity (a
  hit also re-checks it), so pass the *same* function on repeat calls; a
  fresh closure per call is a fresh entry, i.e. a rescan every time.
* This module only caches the **walk**. If your call site does further
  work per path (parsing, stat-ing, …) that is itself expensive, cache that
  result separately — `scan_cached` does not know about it.
