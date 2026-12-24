---@meta
---@module 'lib.nvim.bindings.autocmd.@types'

---@class Lib.AutoCmd.AuGroup.Create
---@field clear fun(name: string): integer # Create/clear a namespaced augroup

---@class Lib.AutoCmd.AuGroup
---@field create Lib.AutoCmd.AuGroup.Create

---@class Lib.Autocmd.Args
---@field id integer Autocommand ID
---@field event string Event name
---@field group integer|nil Augroup ID
---@field match string Matched pattern
---@field buf integer Buffer number
---@field file string Filename
---@field data any Event-specific data

--- What a `write_guard` function gets.
---@class Lib.Autocmd.WriteGuardArgs
---@field event "BufWritePre"
---@field buf integer
---@field file string   # the name the buffer is written to
---@field match string  # the same as a full path

---@class LibAutocmdOpts
---@field group? string|integer
---@field pattern? string|string[]
---@field buffer? integer  # Buffer-local autocmd; mutually exclusive with pattern.
---@field desc? string
---@field once? boolean
---@field nested? boolean
---@field src? string  # Override the recorded `file:line`; for a wrapper creating an autocmd on a caller's behalf.
---@field raw? boolean  # Install the callback unwrapped, so a `true` return deletes the autocmd. It does not make `error()` cancel a write: see `write_guard()`.
---@field _command? string  # Internal, for `write_guard()`: the Vim command to install instead of the callback.
---@field record? boolean  # `false`: do not record it (throwaway per-window autocmds of a popup). Default: recorded.

---@class Lib.AutoCmd
---@field norm_events fun(ev: any, fallback: string[]): string[] # Normalize event configuration to a non-empty list.
---@field norm_pattern fun(pat: any): string|string[] # Normalize an autocmd pattern field.
---@field group fun(name: string, clear: boolean|nil): integer # Create autocommand group
---@field create fun(event: string|string[], callback: (fun(args:Lib.Autocmd.Args): boolean|nil), opts: LibAutocmdOpts|nil): integer # Create autocommand, returns its id. A `true` return from the callback deletes the autocmd (native behaviour; needs `opts.raw`).
---@field write_guard fun(guard: (fun(args: Lib.Autocmd.WriteGuardArgs): boolean|string|nil), opts: LibAutocmdOpts|nil): integer # Ask before a buffer is written; a returned string (the reason), `false` or an error cancels the write.
---@field on_modified fun(callback: (fun(args:Lib.Autocmd.Args): boolean|nil), opts: LibAutocmdOpts|nil): integer # `BufModifiedSet`, or `OptionSet modified` where that event is gone (Neovim 0.13+).
---@field delete fun(id: integer): boolean # Delete an autocommand AND forget its record
---@field registered fun(filter: { event?: string, group?: string }|nil): Lib.Autocmd.Record[] # Every autocmd created through this module, newest last.
---@field by_event fun(): table<string, Lib.Autocmd.Record[]> # The same records grouped by event.
---@field get_augroup fun(name: string, opts: { clear?: boolean, prefix?: string }|nil): integer # Augroup registry with optional prefixing and deduplication.
---@field augroup Lib.AutoCmd.AuGroup
---@field dispatcher Lib.Autocmd.Dispatcher
---@field docs Lib.Autocmd.Docs # Generated `bindings/autocmd/` markdown writers (`write`/`check`/`write_all`/`create_usercmd`).

return {}

--- One autocmd as it was actually created, recorded by
--- `lib.nvim.bindings.autocmd.create`. Read it back with `registered()` or
--- `by_event()`.
---@class Lib.Autocmd.Record
---@field id integer          # nvim_create_autocmd's id
---@field events string[]     # always a list, even for a single event
---@field group string|nil    # augroup name, when one was given by name
---@field pattern string|string[]|nil
---@field buffer integer|nil  # set instead of `pattern` for a buffer-local autocmd
---@field desc string|nil
---@field once boolean
---@field src string          # "file:line" of the call site, so the answer says where to look
