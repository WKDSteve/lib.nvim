---@meta
---@module 'lib.nvim.fs.trash.@types'

---@class Lib.Fs.Trash.Result
---@field ok boolean
---@field err? string
---@field no_trash? "put back"|"unsure"  It is still there for want of a trash: the program would have deleted it for good, or nobody can tell and it was not started.
---@field path? string  Where it lies, when it did not go: not always its old place.

---@class Lib.Fs.Trash
---@field trash fun(path: string, cb: fun(ok: boolean, err: string|nil, result: Lib.Fs.Trash.Result|nil)) Send `path` to the OS trash/recycle bin, asynchronously.
---@field trash_many fun(paths: string[], cb: fun(results: Lib.Fs.Trash.Result[])) Send all of `paths`, asynchronously; on Windows with one program.
---@field restore fun(path: string, cb: fun(ok: boolean, err: string|nil)) Put the newest trashed copy of `path` back, asynchronously (Windows, Linux XDG).
---@field restore_blocking fun(path: string): boolean, string|nil Put the newest trashed copy of `path` back, synchronously; never overwrites.
---@field trash_blocking fun(path: string): boolean, string|nil, Lib.Fs.Trash.Result|nil Send `path` to the OS trash/recycle bin, synchronously.

return {}
