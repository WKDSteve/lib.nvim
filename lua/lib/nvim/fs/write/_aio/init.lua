---@module 'lib.nvim.fs.write._aio'
--- The functions of `fs.write._io` for a coroutine of `lib.nvim.async`: each call suspends it until libuv has
--- answered, and the editor goes on meanwhile.

local async = require("lib.nvim.async")
local varargs = require("lib.lua.functions.varargs")

local uv = vim.uv or vim.loop

---@param name string
---@return fun(...): any, string|nil, string|nil
local function awaiting(name)
  return function(...)
    local args = varargs.pack(...)
    local err, result = async.await(function(resume)
      args.n = args.n + 1
      args[args.n] = resume
      -- An error raised here would not reach the coroutine, which is suspended by now.
      local ran, started, start_err = pcall(uv[name], varargs.unpack(args, 1, args.n))
      if not ran or not started then
        resume(tostring(not ran and started or start_err or (name .. " could not be started")))
      end
    end)
    if err then
      return nil, err, tostring(err):match("^(%w+):")
    end
    return result
  end
end

---@type Lib.Fs.Write.Io
return setmetatable({
  main = function()
    async.await(vim.schedule)
  end,
  wait = function(ms)
    async.await(function(resume)
      vim.defer_fn(resume, ms)
    end)
  end,
}, {
  __index = function(io, name)
    if type(name) ~= "string" or name:sub(1, 3) ~= "fs_" or not uv[name] then
      return uv[name]
    end
    local fn = awaiting(name)
    rawset(io, name, fn)
    return fn
  end,
})
