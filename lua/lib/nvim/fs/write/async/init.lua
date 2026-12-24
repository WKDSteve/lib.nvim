---@module 'lib.nvim.fs.write.async'
--- Write a file without blocking the editor. The parent directory is created synchronously; the write is the one of
--- `lib.nvim.fs.write.atomic`, step for step (temp file and rename, or in place with a copy of the old content), so
--- a full disk or a crash leaves the old content.
---
---   require("lib.nvim.fs.write.async")("/tmp/out.txt", "hello", function(ok, err)
---     if not ok then vim.notify("write failed: " .. tostring(err)) end
---   end)
---
--- `cb` is invoked exactly once, on the main loop (wrapped in `vim.schedule`), never before this returns, so it is
--- safe to touch `vim.api.*` from inside it.
---
--- Writes of one file are done in the order they were asked for, whichever name of the file each of them uses: the
--- last one is what stays. That holds among these writes; a synchronous one does not wait for them. When Neovim
--- quits, it waits up to 10 s for the writes under way.
---
--- CDX: unlike its sync "counterpart" `to_file` (and `append`), this does not
--- CDX: append a trailing newline when `content` lacks one — `batch` inherits
--- CDX: that. Divergence looks unintentional given the "counterpart" framing.

require("lib.nvim.fs.write.async.@types")

local aio = require("lib.nvim.fs.write._aio")
local async = require("lib.nvim.async")
local replace = require("lib.nvim.fs.write._replace")
local sync_io = require("lib.nvim.fs.write._io")

local uv = vim.uv or vim.loop
local WINDOWS = package.config:sub(1, 1) == "\\"

-- libuv has four threads for the disk; more writes at once would only hold more files open (a batch of a thousand
-- reaches the limit of the process).
local permits = async.Semaphore.new(16)

---@class Lib.Fs.Write.Async.Job
---@field done boolean
---@field waiters fun()[]

---The last write asked for, by file.
---@type table<string, Lib.Fs.Write.Async.Job>
local last = {}
local pending = 0

---@param path string
---@return string
local function slashes(path)
  return WINDOWS and path:gsub("\\", "/") or path
end

---What tells that two paths are the same file: the name behind all links, and for a file with several names the file
---itself (it is written in place, so it stays the same one).
---@param path string
---@return string[]
local function keys(path)
  local name = uv.fs_realpath(path)
  if name then
    local st = uv.fs_stat(name)
    if st and st.nlink > 1 then
      return { slashes(name), ("%.0f:%.0f"):format(st.dev, st.ino) }
    end
    return { slashes(name) }
  end
  -- not there yet: the name it will have, so that a later call finds the same key
  path = slashes(replace.follow(sync_io, path) or path)
  local folder, file = path:match("^(.*)/([^/]*)$")
  local real = folder and uv.fs_realpath(folder == "" and "/" or folder)
  return { real and slashes(real):gsub("/$", "") .. "/" .. file or path }
end

---Take the place behind every earlier write of the same file.
---@param path string
---@return Lib.Fs.Write.Async.Job job
---@return Lib.Fs.Write.Async.Job[] earlier
---@return string[] names
local function line_up(path)
  local job, earlier, names = { done = false, waiters = {} }, {}, keys(path)
  for _, key in ipairs(names) do
    earlier[#earlier + 1] = last[key]
    last[key] = job
  end
  pending = pending + 1
  return job, earlier, names
end

---@param job Lib.Fs.Write.Async.Job
---@param names string[]
local function finish(job, names)
  job.done = true
  pending = pending - 1
  for _, key in ipairs(names) do
    if last[key] == job then
      last[key] = nil
    end
  end
  for _, waiter in ipairs(job.waiters) do
    waiter()
  end
end

local watched = false

---Quitting must not cut a write short: the process would end in the middle of it.
local function finish_before_exit()
  if watched then
    return
  end
  watched = true
  vim.api.nvim_create_autocmd({ "VimLeavePre", "VimLeave" }, {
    group = vim.api.nvim_create_augroup("lib.nvim.fs.write.async", { clear = true }),
    callback = function()
      vim.wait(10000, function()
        return pending == 0
      end, 5)
    end,
  })
end

---@param path string
---@param content string
---@param cb fun(ok: boolean, err: string|nil)
return function(path, content, cb)
  local dir = vim.fn.fnamemodify(path, ":h")
  if dir == "" then
    vim.schedule(function()
      cb(false, "Invalid directory for path: " .. path)
    end)
    return
  end
  local ok_mkdir, err_mkdir = pcall(vim.fn.mkdir, dir, "p")
  if not ok_mkdir then
    vim.schedule(function()
      cb(false, "mkdir failed: " .. tostring(err_mkdir))
    end)
    return
  end
  if not path:find("^/") and not path:find("^\\") and not path:find("^%a:") then
    path = uv.cwd() .. "/" .. path -- the write may have to wait, and the folder may be another one by then
  end
  finish_before_exit()
  local job, earlier, names = line_up(path)

  async.run(function()
    for _, before in ipairs(earlier) do
      if not before.done then
        async.await(function(resume)
          before.waiters[#before.waiters + 1] = resume
        end)
      end
    end
    permits:acquire()
    -- 438 == 0666, less the umask
    local ran, ok, err = pcall(replace.write, aio, path, content, { mode = 438 })
    finish(job, names)
    permits:release()
    if not ran then
      return false, "write failed: " .. tostring(ok)
    end
    return ok, err
  end, cb, { tag = "lib.nvim.fs.write.async" })
end
