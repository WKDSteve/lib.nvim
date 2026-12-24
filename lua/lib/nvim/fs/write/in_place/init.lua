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
local retry = require("lib.nvim.cross.fs.mutate._retry")
local with_lock = require("lib.nvim.fs.with_lock")

local bit = require("bit")
local uv = vim.uv or vim.loop

-- The systems whose own copy keeps the modification time (`CopyFileW`, `copyfile`).
local KEEPS_TIME = jit ~= nil and (jit.os == "Windows" or jit.os == "OSX")

---The folder of the locks, and of the copies whose own folder takes no new file. Nil in a fast event.
---@return string|nil
local function state_dir()
  local ok, dir = pcall(vim.fn.stdpath, "state")
  return ok and dir .. "/lib.nvim/in_place" or nil
end

---Replace the content behind `fd`. The file is cut only once the new bytes are in it.
---@param io Lib.Fs.Write.Io
---@param fd integer
---@param content string|Lib.Fs.Write.Source
---@return boolean ok
---@return string|nil err
local function fill(io, fd, content)
  local size, err = fd_io.put(io, fd, content)
  if not size then
    return false, err
  end
  local cut, cut_err = io.fs_ftruncate(fd, size)
  if not cut then
    return false, tostring(cut_err)
  end
  return fd_io.sync(io, fd)
end

---Copy the old content into a file of its own that only the owner can read. It stays open: from there it is put back.
---@param io Lib.Fs.Write.Io
---@param old Lib.Fs.Write.Source
---@param dir string|nil
---@return Lib.Fs.Write.Source|nil copy
---@return string|nil err
local function keep(io, old, dir)
  local bases = { old.path .. ".kept" }
  if dir then
    bases[#bases + 1] = ("%s/%s.kept"):format(
      dir,
      (old.path:match("[^/\\]+$") or "file"):sub(1, 100)
    )
  end
  bases[#bases + 1] = uv.os_tmpdir() .. "/lib.nvim.kept"
  local first_err
  for _, base in ipairs(bases) do
    local fd, copy, err = fd_io.create(io, function()
      return fd_io.name(base)
    end, 384, "wx+") -- 0600
    if fd and copy then
      local size, ok
      size, err = fd_io.put(io, fd, old)
      if size then
        ok, err = fd_io.sync(io, fd)
      end
      if ok then
        return { path = copy, fd = fd, size = size }
      end
      io.fs_close(fd)
      pcall(io.fs_unlink, copy)
    end
    first_err = first_err or tostring(err)
  end
  return nil, first_err
end

---@param io Lib.Fs.Write.Io
---@param path string
---@param content string|Lib.Fs.Write.Source
---@param dir string|nil
---@return boolean ok
---@return string|nil err
local function overwrite(io, path, content, dir)
  local fd
  -- "r+" does not empty the file: the old bytes stay until new ones replace them.
  local opened, open_err = retry.run(function()
    local err
    fd, err = io.fs_open(path, "r+", 438)
    return fd ~= nil, err
  end, { wait = io.wait })
  if not opened then
    return false, "open failed: " .. tostring(open_err)
  end
  local first, read_err = io.fs_read(fd, 1, 0)
  if not first then
    io.fs_close(fd)
    return false, "open failed: the old content cannot be read: " .. tostring(read_err)
  end
  local copy, copy_err
  if first ~= "" then
    copy, copy_err = keep(io, { path = path, fd = fd }, dir)
    if not copy then
      io.fs_close(fd)
      return false,
        "write failed: the file is as it was, no copy of it could be made: " .. tostring(copy_err)
    end
  end
  -- A copied file brings its mode along. Until all of it is there only what both modes allow: either content may be
  -- private.
  local from = type(content) ~= "string" and content.stat
  local was = from and io.fs_fstat(fd)
  if from and was then
    pcall(io.fs_fchmod, fd, bit.band(from.mode, was.mode, 4095))
  end
  local ok, err = fill(io, fd, content)
  if ok and from then
    pcall(io.fs_fchmod, fd, from.mode % 4096)
  end
  if ok and from and KEEPS_TIME then
    pcall(io.fs_futime, fd, from.atime.sec, from.mtime.sec + from.mtime.nsec / 1e9)
  end
  local restored = not ok and fill(io, fd, copy or "")
  if not ok and was then
    pcall(io.fs_fchmod, fd, was.mode % 4096)
  end
  local closed, close_err = io.fs_close(fd)
  if copy then
    io.fs_close(copy.fd)
    if closed and (ok or restored) then
      pcall(io.fs_unlink, copy.path)
      copy = nil
    end
  end
  if ok and closed then
    return true
  end
  err = "write failed: " .. tostring(err or close_err)
  if copy then
    err = ("%s; the old content could not be put back, it is in %s"):format(err, copy.path)
  end
  return false, err
end

---@param io Lib.Fs.Write.Io
---@param path string
---@param content string|Lib.Fs.Write.Source
---@param mode integer
---@return boolean ok
---@return string|nil err
local function create(io, path, content, mode)
  if type(content) ~= "string" then
    -- libuv removes what it has made when the copy fails
    local copied, copy_err = io.fs_copyfile(content.path, path, { excl = true })
    return copied == true, not copied and "write failed: " .. tostring(copy_err) or nil
  end
  local fd, open_err = io.fs_open(path, "wx", mode)
  if not fd then
    return false, "open failed: " .. tostring(open_err)
  end
  local ok, err = fd_io.write(io, fd, content, 0)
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
---@param content string|Lib.Fs.Write.Source  # written byte for byte
---@param io? Lib.Fs.Write.Io  # how to reach the disk (default: wait for each step)
---@param mode? integer  # of a file that is not there yet, less the umask (default 0644)
---@return boolean ok
---@return string|nil err
return function(path, content, io, mode)
  io = io or sync_io
  if not io.fs_ftruncate then
    -- the plain Lua stand-in for libuv (docmap.nvim's standalone build) can only replace a file
    return false, "open failed: this host cannot write into a file: " .. path
  end
  local st = io.fs_stat(path)
  if not st then
    return create(io, path, content, mode or 420)
  end
  io.main()
  local dir = state_dir()
  if not dir then
    return overwrite(io, path, content)
  end
  local ran, done, lock_err, info = pcall(
    with_lock,
    ("%s/%.0f-%.0f"):format(dir, st.dev, st.ino),
    function()
      return { overwrite(io, path, content, dir) }
    end,
    { wait = io.wait }
  )
  if ran and type(done) == "table" then
    return done[1], done[2]
  end
  if ran and info and info.code == "io" then
    -- no lock can be made here (a state folder that cannot be written): one writer is the normal case
    return overwrite(io, path, content, dir)
  end
  return false, "write failed: " .. tostring(ran and lock_err or done)
end
