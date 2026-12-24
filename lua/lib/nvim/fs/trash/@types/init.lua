---@meta
---@module 'lib.nvim.fs.trash.@types'

---@class Lib.Fs.Trash.Result
---@field ok boolean
---@field err? string
---@field late? boolean  The program was ended by a timeout: it may have been at it still.
---@field no_trash? "put back"|"unsure"  It is still there for want of a trash: the program would have deleted it for good, or nobody can tell and it was not started.
---@field path? string  Where it lies, when it did not go: not always its old place.

---@class Lib.Fs.Trash.Identity
---@field type string
---@field dev integer
---@field ino integer
---@field size? integer  Not of a folder.
---@field mtime? { sec: integer, nsec: integer }  Not of a folder.

---@class Lib.Fs.Trash
---@field trash fun(path: string, cb: fun(ok: boolean, err: string|nil, result: Lib.Fs.Trash.Result|nil)) Send `path` to the OS trash/recycle bin, asynchronously.
---@field trash_many fun(paths: string[], cb: fun(results: Lib.Fs.Trash.Result[])) Send all of `paths`, asynchronously; on Windows with one program.
---@field restore fun(path: string, cb: fun(ok: boolean, err: string|nil)) Put the newest trashed copy of `path` back, asynchronously (Windows, Linux XDG).
---@field restore_blocking fun(path: string): boolean, string|nil Put the newest trashed copy of `path` back, synchronously; never overwrites.
---@field trash_blocking fun(path: string): boolean, string|nil, Lib.Fs.Trash.Result|nil Send `path` to the OS trash/recycle bin, synchronously.
---@field identity fun(path: string): Lib.Fs.Trash.Identity|nil What lies at `path`, to be compared later.
---@field is_same fun(path: string, id: Lib.Fs.Trash.Identity|nil): boolean Whether it is still that.

return {}
