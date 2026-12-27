---@meta
---@module 'lib.nvim.cross.executable.@types'

---`require("lib.nvim.cross.executable")` itself: PATH resolution + Mason
---binary lookup, memoized per name.
---@class Lib.Cross.Executable
---@field exists fun(name: string): boolean
---@field path fun(name: string): string|nil
---@field find fun(name_or_candidates: string|string[]): string|nil
---@field mason_bin fun(package_name: string): string|nil
---@field clear fun(name?: string): nil
---@field warm fun(): nil
---@field program fun(name: string, opts?: Lib.Cross.Executable.ProgramOpts): string|nil
---@field argv0 fun(name: string, opts?: Lib.Cross.Executable.ProgramOpts): string
---@field argv fun(argv: any, opts?: Lib.Cross.Executable.ProgramOpts): any
---@field installed fun(name: string): boolean

---@class Lib.Cross.Executable.ProgramOpts
---@field env? table  Environment of the child (`name -> value`, or a list of "NAME=value"): its $PATH is searched too.
---@field uv? boolean  The start is a `uv.spawn`: `.com` / `.exe` only, on the $PATH of `env` when it names one.

return {}
