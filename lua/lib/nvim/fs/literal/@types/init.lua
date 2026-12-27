---@meta
---@module 'lib.nvim.fs.literal.@types'

---The options of `vim.fs.dir` (Neovim 0.12), taken by `literal.dir` on every supported Neovim.
---@class Lib.Fs.Literal.DirOpts
---@field depth? integer How many levels to list. Default 1.
---@field skip? fun(dir_name: string): boolean? Asked with a folder's path relative to the listed one, before it is entered (with `depth` > 1); `false` leaves it out.
---@field follow? boolean Walk linked folders too. Default false.
