---@meta
---@module 'lib.nvim.fs.jsonl.@types'

---@class Lib.Fs.Jsonl.Opts
---@field max_bytes? integer Read at most this many bytes; a line cut by the limit is dropped and `info.truncated` is set
---@field max_lines? integer Return at most this many records; `info.truncated` is set when more would have followed
---@field max_line_bytes? integer A line longer than this is skipped (counted in `info.skipped`), never held whole
---@field luanil? boolean Decode JSON `null` in objects and arrays as `nil` instead of `vim.NIL`

---@class Lib.Fs.Jsonl.Info
---@field skipped integer Lines that did not decode or were longer than `max_line_bytes` (blank lines are not counted)
---@field truncated boolean A limit (`max_bytes`, `max_lines`) or a read error stopped the read before the end
---@field bytes integer Bytes read so far
---@field err? string Why nothing was read (not found, not a regular file, open failed), or why the read broke off
---@field close fun() Close the file early (`iter`); calling it twice is harmless

---@class Lib.Fs.Jsonl
---@field read fun(path: string, opts?: Lib.Fs.Jsonl.Opts): any[], Lib.Fs.Jsonl.Info
---@field iter fun(path: string, opts?: Lib.Fs.Jsonl.Opts): fun(): any|nil, Lib.Fs.Jsonl.Info

return {}
