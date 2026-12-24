---@meta
---@module 'lib.nvim.cross.fs.mutate.@types'

---Retry behaviour for a single mutation. Defaults come from
---`require("lib.nvim.cross.fs.mutate").defaults`.
---@class Lib.Cross.Fs.Mutate.RetryOpts
---@field attempts? integer Maximum attempts including the first (default `3` on Windows, `1` elsewhere)
---@field backoff_ms? integer Base delay between attempts, doubled each round (default `50`)
---@field wait? fun(ms: integer) How to pass the time between two attempts (default `vim.wait`)
---@field on_retry? fun(attempt: integer, err: string) Called before each retry, e.g. to release own handles on the path

---@class Lib.Cross.Fs.Mutate.TargetOpts: Lib.Cross.Fs.Mutate.RetryOpts
---@field excl? boolean Fail with `EEXIST` when the target is there, be it a link that points to nothing (default: replace it)

---@class Lib.Cross.Fs.Mutate
---@field has_excl true `copy_file` and `rename_file` know `excl`; an older lib.nvim has no such field
---@field defaults Lib.Cross.Fs.Mutate.RetryOpts
---@field retry fun(op: (fun(): boolean|nil, string|nil), opts?: Lib.Cross.Fs.Mutate.RetryOpts): boolean, string|nil
---@field delete_file fun(path: string, opts?: Lib.Cross.Fs.Mutate.RetryOpts): boolean, string|nil
---@field copy_file fun(src: string, dst: string, opts?: Lib.Cross.Fs.Mutate.TargetOpts): boolean, string|nil # the old `dst` stays until the copy is complete
---@field rename_file fun(src: string, dst: string, opts?: Lib.Cross.Fs.Mutate.TargetOpts): boolean, string|nil
---@field is_respelling fun(src: string, dst: string): boolean # `dst` is the name of `src` in other upper and lower case, and the file system ignores case
---@field mkdir_p fun(path: string, opts?: Lib.Cross.Fs.Mutate.RetryOpts): boolean, string|nil
---@field rmdir fun(path: string, opts?: Lib.Cross.Fs.Mutate.RetryOpts): boolean, string|nil
---@field symlink fun(target: string, link_path: string, is_dir?: boolean, opts?: Lib.Cross.Fs.Mutate.RetryOpts): boolean, string|nil
---@field hardlink fun(target: string, link_path: string, opts?: Lib.Cross.Fs.Mutate.RetryOpts): boolean, string|nil

return {}
