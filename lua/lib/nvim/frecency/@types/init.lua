---@meta
---@module 'lib.nvim.frecency.@types'

---One recorded key: how often it has been chosen, and when it last was.
---Serialised exactly like this, so the on-disk form is readable and a store
---written by an older version stays loadable.
---@class Lib.Frecency.Entry
---@field count integer Number of recorded visits.
---@field last integer `os.time()` of the most recent visit.

---@class Lib.Frecency.Opts
---@field namespace string Identifies the store, and names its file. One flat, filesystem-safe identifier — it is used in the path unsanitised, exactly as `lib.nvim.cache.disk` documents for its own namespaces. Two consumers must not share one: a picker ranking file paths and a resolver ranking alternates would otherwise train each other's rankings.
---@field dir? string Parent directory (default `stdpath("data")/lib.nvim/frecency`). `stdpath("data")`, not `stdpath("cache")`: these counts are earned over months of use and cannot be regenerated, which is exactly what separates them from a cache.
---@field autoflush? boolean Register a `VimLeavePre` flush (default `true`). Off for a store the caller flushes itself, and for tests.

---A store handle. One per namespace — see `lib.nvim.frecency.store`.
---@class Lib.Frecency.Store
---@field namespace string The namespace this handle was opened for.
---@field record fun(self: Lib.Frecency.Store, key: string): nil Count a visit to `key`. In-memory; persisted by `flush`.
---@field score fun(self: Lib.Frecency.Store, key: string): number Frecency score, `0` for a key never recorded. Never touches disk after the first load.
---@field lookup fun(self: Lib.Frecency.Store, keys: string[], weight?: number): table<string, number> `key -> score × weight` for exactly the keys given, omitting the ones scoring zero. `weight` (default `1.0`) is an argument rather than a store property because it belongs to the caller's configuration, which can change while a cached handle lives on.
---@field seed fun(self: Lib.Frecency.Store, incoming: table<string, Lib.Frecency.Entry>): boolean Adopt counts from elsewhere — a store this module did not write, or a consumer's own pre-extraction format. Refused (returns `false`) on a store that already holds anything, so a repeated migration cannot overwrite real history. Entries are validated and copied field by field.
---@field flush fun(self: Lib.Frecency.Store): boolean, string? Write pending visits. `true` when nothing changed or the write succeeded. `false, err` when the write failed, or when the store file exists but could not be read on load — an empty in-memory table is then not written over the only copy of the history; the visits stay pending for a later flush. A file that decoded as invalid JSON is overwritten (its bytes were already backed up next to it by `lib.nvim.cache.disk`; when that backup failed, the save is refused and `flush` answers `false, err`).
---@field clear fun(self: Lib.Frecency.Store): nil Forget everything, in memory and on disk.
---@field reset fun(self: Lib.Frecency.Store): nil Test-only: drop the in-memory copy so the next call re-reads from disk. Leaves the file alone.

--- `lib.nvim.frecency` module surface. Referenced by the `Lib` facade as
--- `lib.frecency` long before it was declared anywhere.
---@class Lib.Frecency
---@field store fun(opts: Lib.Frecency.Opts): Lib.Frecency.Store Handle for `opts.namespace`, created on first call and reused afterwards.
---@field _reset_handles fun(): nil Test-only: forget every live handle. Touches nothing on disk.

return {}
