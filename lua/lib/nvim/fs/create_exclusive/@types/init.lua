---@meta
---@module 'lib.nvim.fs.create_exclusive.@types'

---@class Lib.Fs.CreateExclusive
---@field EXISTS string                       The error answered when the file was already there (`"exists"`).
---@field is_exists fun(err: any): boolean    Whether an error is `EXISTS`.
---@overload fun(path: string, content: string, opts?: Lib.Fs.CreateExclusiveOpts): boolean, string|nil
local CreateExclusive = {}

---@class Lib.Fs.CreateExclusiveOpts
---@field mode? integer  Permission bits of the new file, less the umask (default 420, `0644`).
---@field sync? boolean  Flush the bytes to the disk before answering (default false).

return CreateExclusive
