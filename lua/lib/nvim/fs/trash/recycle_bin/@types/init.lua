---@meta
---@module 'lib.nvim.fs.trash.recycle_bin.@types'

---@class Lib.Fs.RecycleBin.Opts
---@field blocking? boolean  Wait for the program; `cb` has run when `send` returns.
---@field timeout_ms? integer  End the program after this long.
---@field unchecked? boolean  Send the items without any check: the person was asked and agreed that they may be gone for good. An item in hand is still refused.
---@field for_good? boolean  Delete the items for good, not by way of the bin, after the person agreed.

---@class Lib.Fs.RecycleBin.Held
---@field path string
---@field guard string  The second link.
---@field nlink integer  How many links there are while `path` is where it was, or in the bin.
---@field ino integer
---@field dev integer
---@field stat uv.fs_stat.result  The second link when it was made.
---@field sure boolean  Whether the link count is up to date at any time (`counts_links`).

---@class Lib.Fs.RecycleBin.Bin
---@field letter string  The drive.
---@field size integer  Of a file, else 0.
---@field folder boolean  A folder, not a link to one: the script adds its files up.
---@field long? integer  How many characters its path is longer than written (a short name like `RUNNER~1`).
---@field held boolean  It has a second link: sent also where there is no bin at all.

---@class Lib.Fs.RecycleBin.Target
---@field path string  As Windows writes it.
---@field is_dir boolean
---@field bin Lib.Fs.RecycleBin.Bin?  Only sent when that drive is sure to have a bin that is large enough.
---@field gone boolean?  Deleted for good.

return {}
