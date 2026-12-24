---@module 'lib.nvim.fs.write._fd'
--- The steps `fs.write.atomic` and `fs.write.in_place` share: a new file under a name nobody holds, a write that
--- goes on until every byte is taken, and a flush that tells a lost byte from a file system that cannot flush.

local uv = vim.uv or vim.loop

---A file whose content is to be written, in place of the content itself: it need not fit into the memory.
---@class Lib.Fs.Write.Source
---@field path string
---@field fd integer  # open for reading
---@field stat? uv.fs_stat.result  # of a file to copy: the copy gets its mode
---@field size? integer  # bytes to take (default: all there are)

local CHUNK = 1048576

local M = {}

---`<base>.<pid>.<hrtime>`: a name no other call or process has.
---@param base string
---@return string
function M.name(base)
  return ("%s.%d.%d"):format(base, uv.os_getpid(), uv.hrtime())
end

---Create a new file. The open is exclusive, so a file or link that sits at the name already is never written
---through; another name is taken then.
---@param io Lib.Fs.Write.Io
---@param next_name fun(): string  # asked again when a name is taken
---@param mode integer  # less the umask
---@param flags? string  # default "wx"; "wx+" to read it as well
---@return integer|nil fd
---@return string|nil name
---@return string|nil err
---@return string|nil code  # libuv's word for the error, "ENOSPC"
function M.create(io, next_name, mode, flags)
  local err, code
  for _ = 1, 8 do
    local name = next_name()
    -- Looked at first: on Windows the exclusive open follows a link that points to nothing.
    if io.fs_lstat(name) then
      err, code = "EEXIST: file already exists: " .. name, "EEXIST"
    else
      local fd
      fd, err, code = io.fs_open(name, flags or "wx", mode)
      if fd then
        return fd, name
      end
      if code ~= "EEXIST" then
        break
      end
    end
  end
  return nil, nil, tostring(err), code
end

---Write all of `text`. One call may take less than it was given (a disk that fills up, a file size limit, 2 GiB at
---once); the next one goes on behind it or names the reason.
---@param io Lib.Fs.Write.Io
---@param fd integer
---@param text string
---@param at integer  # offset of the first byte; -1 writes where the handle stands (a pipe has no offsets)
---@return boolean ok
---@return string|nil err
function M.write(io, fd, text, at)
  local done = 0
  repeat
    local taken, err =
      io.fs_write(fd, done == 0 and text or text:sub(done + 1), at < 0 and at or at + done)
    if not taken then
      return false, tostring(err)
    end
    done = done + taken
    if taken == 0 and done < #text then
      return false, ("only %d of %d bytes were taken"):format(done, #text)
    end
  until done >= #text
  return true
end

---Write the whole content from the start of the file on.
---@param io Lib.Fs.Write.Io
---@param fd integer
---@param content string|Lib.Fs.Write.Source
---@return integer|nil size
---@return string|nil err
function M.put(io, fd, content)
  if type(content) == "string" then
    local ok, err = M.write(io, fd, content, 0)
    return ok and #content or nil, err
  end
  local at, size = 0, content.size or math.huge
  while at < size do
    local part, read_err = io.fs_read(content.fd, math.min(CHUNK, size - at), at)
    if not part then
      return nil, tostring(read_err)
    end
    if part == "" then
      break
    end
    local ok, err = M.write(io, fd, part, at)
    if not ok then
      return nil, err
    end
    at = at + #part
  end
  return at
end

local LOST = { EIO = true, ENOSPC = true, EDQUOT = true }

---Flush to the disk. A file system that cannot flush (some network shares) is no failure; one that says here that
---the bytes did not arrive is.
---@param io Lib.Fs.Write.Io
---@param fd integer
---@return boolean ok
---@return string|nil err
function M.sync(io, fd)
  local ran, synced, err, code = pcall(io.fs_fsync, fd)
  if ran and not synced and LOST[code] then
    return false, tostring(err)
  end
  return true
end

return M
