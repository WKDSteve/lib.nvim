---@module 'lib.nvim.fs.write.in_place'
--- Write into a file that is there instead of replacing it: the way `lib.nvim.fs.write.atomic` takes where a rename
--- is refused or would be wrong (several hard links, a folder that takes no new file, a foreign owner). Call
--- `atomic`; it decides.
---
--- A write that breaks off would leave a cut file. So the old content is copied to a file of its own first
--- (`<path>.kept.<pid>.<hrtime>`, or below `stdpath("state")/lib.nvim/in_place`, or in the temp folder; readable for
--- the owner only). When the write fails the old content is put back; when that fails too, the copy stays and the
--- error names it. A crash leaves the copy as well. Without a copy nothing is written.
---
--- Two writers of one file take turns, whichever of its names they use: the lock is made from device and inode. A
--- reader can still see a half-written file while the write runs, which only a rename avoids.
---
--- That this module exists tells a plugin that `atomic` handles these cases.

local fd_io = require("lib.nvim.fs.write._fd")
local sync_io = require("lib.nvim.fs.write._io")
local mutate = require("lib.nvim.cross.fs.mutate")
local with_lock = require("lib.nvim.fs.with_lock")

local uv = vim.uv or vim.loop

---The folder of the locks, and of the copies whose own folder takes no new file. Nil in a fast event.
---@return string|nil
local function state_dir()
  local ok, dir = pcall(vim.fn.stdpath, "state")
  return ok and dir .. "/lib.nvim/in_place" or nil
end

---@param io Lib.Fs.Write.Io
---@param fd integer
---@return string|nil content
---@return string|nil err
local function read_all(io, fd)
  local parts, at = {}, 0
  while true do
    local part, err = io.fs_read(fd, 1048576, at)
    if not part then
      return nil, tostring(err)
    end
    if part == "" then
      return table.concat(parts)
    end
    parts[#parts + 1] = part
    at = at + #part
  end
end

---Replace the content behind `fd`. The file is cut only once the new bytes are in it.
---@param io Lib.Fs.Write.Io
---@param fd integer
---@param text string
---@return boolean ok
---@return string|nil err
local function fill(io, fd, text)
  local ok, err = fd_io.write(io, fd, text, 0)
  if not ok then
    return false, err
  end
  local cut, cut_err = io.fs_ftruncate(fd, #text)
  if not cut then
    return false, tostring(cut_err)
  end
  return fd_io.sync(io, fd)
end

---Put `text` into a file of its own that only the owner can read.
---@param io Lib.Fs.Write.Io
---@param path string  # the file it is the content of
---@param text string
---@param dir string|nil
---@return string|nil copy
---@return string|nil err
local function keep(io, path, text, dir)
  local bases = { path .. ".kept" }
  if dir then
    bases[#bases + 1] = ("%s/%s.kept"):format(dir, (path:match("[^/\\]+$") or "file"):sub(1, 100))
  end
  bases[#bases + 1] = uv.os_tmpdir() .. "/lib.nvim.kept"
  local first_err
  for _, base in ipairs(bases) do
    local fd, copy, err = fd_io.create(io, function()
      return fd_io.name(base)
    end, 384) -- 0600
    if fd and copy then
      local ok
      ok, err = fd_io.write(io, fd, text, 0)
      if ok then
        ok, err = fd_io.sync(io, fd)
      end
      local closed, close_err = io.fs_close(fd)
      if ok and closed then
        return copy
      end
      err = err or close_err
      pcall(io.fs_unlink, copy)
    end
    first_err = first_err or tostring(err)
  end
  return nil, first_err
end

---@param io Lib.Fs.Write.Io
---@param path string
---@param text string
---@param dir string|nil
---@return boolean ok
---@return string|nil err
local function overwrite(io, path, text, dir)
  local fd
  -- "r+" does not empty the file: the old bytes stay until new ones replace them.
  local opened, open_err = mutate.retry(function()
    local err
    fd, err = io.fs_open(path, "r+", 438)
    return fd ~= nil, err
  end, { wait = io.wait })
  if not opened then
    return false, "open failed: " .. tostring(open_err)
  end
  local old, read_err = read_all(io, fd)
  if not old then
    io.fs_close(fd)
    return false, "open failed: the old content cannot be read: " .. tostring(read_err)
  end
  local copy, copy_err
  if old ~= "" then
    copy, copy_err = keep(io, path, old, dir)
    if not copy then
      io.fs_close(fd)
      return false,
        "write failed: the file is as it was, no copy of it could be made: " .. tostring(copy_err)
    end
  end
  local ok, err = fill(io, fd, text)
  local restored = not ok and fill(io, fd, old)
  local closed, close_err = io.fs_close(fd)
  if copy and closed and (ok or restored) then
    pcall(io.fs_unlink, copy)
    copy = nil
  end
  if ok and closed then
    return true
  end
  err = "write failed: " .. tostring(err or close_err)
  if copy then
    err = ("%s; the old content could not be put back, it is in %s"):format(err, copy)
  end
  return false, err
end

---@param io Lib.Fs.Write.Io
---@param path string
---@param text string
---@param mode integer
---@return boolean ok
---@return string|nil err
local function create(io, path, text, mode)
  local fd, open_err = io.fs_open(path, "wx", mode)
  if not fd then
    return false, "open failed: " .. tostring(open_err)
  end
  local ok, err = fd_io.write(io, fd, text, 0)
  if ok then
    ok, err = fd_io.sync(io, fd)
  end
  local closed, close_err = io.fs_close(fd)
  if ok and closed then
    return true
  end
  pcall(io.fs_unlink, path)
  return false, "write failed: " .. tostring(err or close_err)
end

---@param path string  # a file, or a name that is not taken; no link that points to nothing
---@param text string  # written byte for byte
---@param io? Lib.Fs.Write.Io  # how to reach the disk (default: wait for each step)
---@param mode? integer  # of a file that is not there yet, less the umask (default 0644)
---@return boolean ok
---@return string|nil err
return function(path, text, io, mode)
  io = io or sync_io
  if not io.fs_ftruncate then
    -- the plain Lua stand-in for libuv (docmap.nvim's standalone build) can only replace a file
    return false, "open failed: this host cannot write into a file: " .. path
  end
  local st = io.fs_stat(path)
  if not st then
    return create(io, path, text, mode or 420)
  end
  io.main()
  local dir = state_dir()
  if not dir then
    return overwrite(io, path, text)
  end
  local ran, done, lock_err, info = pcall(
    with_lock,
    ("%s/%.0f-%.0f"):format(dir, st.dev, st.ino),
    function()
      return { overwrite(io, path, text, dir) }
    end,
    { wait = io.wait }
  )
  if ran and type(done) == "table" then
    return done[1], done[2]
  end
  if ran and info and info.code == "io" then
    -- no lock can be made here (a state folder that cannot be written): one writer is the normal case
    return overwrite(io, path, text, dir)
  end
  return false, "write failed: " .. tostring(ran and lock_err or done)
end
