---@module 'lib.nvim.fs.write._io'
--- How `fs.write` reaches the disk. The steps and the rules of a write exist once (`fs.write._replace`,
--- `fs.write.in_place`); they are handed a table and call `io.fs_open(...)` and so on as they would call libuv:
--- `result`, or `nil, message, code`. This one calls libuv and waits for it. `fs.write._aio` has the same functions
--- for a coroutine, which each of them suspends.
---
--- Besides libuv's functions there are `main()` (come back to where `vim.fn` may be called) and `wait(ms)`.

local uv = vim.uv or vim.loop

---@class Lib.Fs.Write.Io
---@field main fun()
---@field wait fun(ms: integer)
---@field [string] any  # the functions of libuv

---@type Lib.Fs.Write.Io
return setmetatable({
  main = function() end,
  wait = function(ms)
    vim.wait(ms)
  end,
}, {
  __index = function(_, name)
    return uv[name]
  end,
})
