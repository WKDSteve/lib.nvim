---@module 'lib.nvim.fs.write._replace'
--- The write behind `fs.write.atomic`, `fs.write.async` and `cross.fs.mutate.copy_file`: every decision is made here, once (what they are is said
--- at `atomic`). The caller says through `io` (`fs.write._io`) whether a step waits or suspends (`fs.write._aio`).

local fd_io = require("lib.nvim.fs.write._fd")
local in_place = require("lib.nvim.fs.write.in_place")
local rename_new = require("lib.nvim.cross.fs.mutate._rename_new")
local retry = require("lib.nvim.cross.fs.mutate._retry")

local WINDOWS = package.config:sub(1, 1) == "\\"

local M = {}

---The name a link that points to nothing leads to in the end; nil when the links go in a circle.
---@param io Lib.Fs.Write.Io
---@param path string
---@return string|nil
function M.follow(io, path)
  for _ = 1, 40 do
    local target = io.fs_readlink(path)
    if not target then
      return path
    end
    local absolute = target:match("^/") or (WINDOWS and target:match("^[%a\\]:?[/\\]"))
    -- `..` in a target is left to the system: the folder of the link may be a link itself
    local folder = path:match(WINDOWS and "^(.*[/\\])" or "^(.*/)") or ""
    path = absolute and target or folder .. target
  end
end

---Write into what is no plain file (`/dev/stdout`, a named pipe): there is no old content to lose.
---@param io Lib.Fs.Write.Io
---@param path string
---@param content string
---@return boolean ok
---@return string|nil err
local function pour(io, path, content)
  local fd, open_err = io.fs_open(path, "w", 420)
  if not fd then
    return false, "open failed: " .. tostring(open_err)
  end
  local ok, err = fd_io.write(io, fd, content, -1)
  local closed, close_err = io.fs_close(fd)
  if not ok or not closed then
    return false, "write failed: " .. tostring(err or close_err)
  end
  return true, nil
end

---Give the new file the owner and the mode of the one it replaces. A copy has the mode of its source already.
---@param io Lib.Fs.Write.Io
---@param fd integer
---@param old uv.fs_stat.result
---@param copied boolean
---@return boolean ok  # false: it would belong to somebody else
local function take_over(io, fd, old, copied)
  local made = io.fs_fstat(fd)
  -- compared with the file just made, not with the user id: a network share may name its own (0 everywhere on Windows)
  if made and (made.uid ~= old.uid or made.gid ~= old.gid) then
    if not io.fs_fchown(fd, old.uid, old.gid) then
      return false
    end
  end
  local mode = (copied and made or old).mode
  pcall(io.fs_fchmod, fd, mode % 4096) -- after the owner: a new one takes the setuid bit away
  return true
end

---Fill the temp file with a copy, made by the system: it needs no memory and can share the blocks.
---@param io Lib.Fs.Write.Io
---@param source Lib.Fs.Write.Source
---@param tmp string
---@param again Lib.Cross.Fs.Mutate.RetryOpts
---@param reopen boolean
---@return boolean ok
---@return string|nil err
---@return integer|nil fd  # with `reopen`
local function copy_into(io, source, tmp, again, reopen)
  local ok, err = retry.run(function()
    return io.fs_copyfile(source.path, tmp)
  end, again)
  local fd
  if ok and reopen then
    ok, err = retry.run(function()
      local open_err
      fd, open_err = io.fs_open(tmp, "r+", 384)
      if not fd then
        fd = io.fs_open(tmp, "r", 384) -- the copy of a write-protected file
      end
      return fd ~= nil, open_err
    end, again)
  end
  return ok, err, fd
end

---@param code string|nil
---@return boolean
local function disk_full(code)
  return code == "ENOSPC" or code == "EDQUOT"
end

---@param io Lib.Fs.Write.Io
---@param path string
---@param content string|Lib.Fs.Write.Source
---@param why string  # the step that failed, or what a rename would do
---@return boolean ok
---@return string|nil err
local function instead(io, path, content, why)
  local ok, err = in_place(path, content, io)
  if ok then
    return true, nil
  end
  return false, ("%s (written in place, because: %s)"):format(tostring(err), why)
end

---Copy straight to a name that is free, where a temp file cannot be: the exclusive open replaces nothing, and libuv
---removes what it has made when the copy fails.
---@param io Lib.Fs.Write.Io
---@param source Lib.Fs.Write.Source
---@param path string
---@param why string
---@return boolean ok
---@return string|nil err
local function copy_new(io, source, path, why)
  -- looked at first: on Windows the exclusive open follows a link that points to nothing
  if io.fs_lstat(path) then
    return false, "open failed: EEXIST: file already exists: " .. path
  end
  local copied, err, code = io.fs_copyfile(source.path, path, { excl = true })
  if copied then
    return true, nil
  end
  return false, code == "EEXIST" and "open failed: " .. tostring(err) or why
end

---@param io Lib.Fs.Write.Io
---@param path string
---@param content string|Lib.Fs.Write.Source  # a source is for a plain file, or a name that is not taken
---@param opts? Lib.Fs.AtomicOpts|{ mode?: integer, retry?: Lib.Cross.Fs.Mutate.RetryOpts, excl?: boolean }  # `mode`: of a file that is not there yet (0644); `excl`: with a source, only to a name that is free
---@return boolean ok
---@return string|nil err
function M.write(io, path, content, opts)
  opts = opts or {}
  local mode = opts.mode or 420 -- less the umask
  local source = type(content) == "table" and content or nil
  local again = vim.tbl_extend("keep", opts.retry or {}, { wait = io.wait })
  if type(path) ~= "string" or path == "" or not (source or type(content) == "string") then
    return false, "write_atomic needs a path and a string"
  end
  if opts.mkdirp then
    local made, merr = pcall(vim.fn.mkdir, vim.fn.fnamemodify(path, ":h"), "p")
    if not made then
      return false, "mkdir failed: " .. tostring(merr)
    end
  end
  if opts.excl and io.fs_lstat(path) then
    return false, "open failed: EEXIST: file already exists: " .. path
  end
  local old = not opts.excl and io.fs_stat(path) or nil
  local folder = old ~= nil and old.type == "directory" -- the rename refuses it
  if old and not folder and old.type ~= "file" then
    ---@cast content string
    return pour(io, path, content)
  end
  local entry = not opts.excl and io.fs_lstat(path) or nil
  if entry and entry.type == "link" then
    -- A link (a dotfile manager's) stays a link: the rename replaces what it points to.
    local target
    if old then
      target = io.fs_realpath(path)
      if not target then
        return instead(io, path, content, "the link cannot be resolved")
      end
    else
      target = M.follow(io, path)
      if not target then
        return false, "open failed: the link leads nowhere: " .. path
      end
    end
    path = target
  end
  if old and not folder then
    if io.fs_access and not io.fs_access(path, "W") then
      return false, "open failed: EACCES: the file is write-protected: " .. path
    end
    if (old.nlink or 1) > 1 then
      return instead(io, path, content, "the file has several names")
    end
  end

  -- Nobody else can read the new content of an existing file before its mode is known to allow it.
  local fd, tmp, open_err, code = fd_io.create(io, function()
    return opts.tmp_name and opts.tmp_name(path)
      or fd_io.name(path .. "." .. (opts.tag or "atomic-tmp"))
  end, old and 384 or mode) -- 0600 until it is complete
  if not fd or not tmp then
    local why = "open failed: " .. tostring(open_err)
    if folder or disk_full(code) then
      return false, why
    end
    if old then
      return instead(io, path, content, why)
    end
    if source and opts.excl then
      return copy_new(io, source, path, why)
    end
    -- a name so long that only the temp name does not fit; everything else fails here the same way
    if in_place(path, content, io, mode) then
      return true, nil
    end
    return false, why
  end
  local wrote, write_err
  if source then
    io.fs_close(fd) -- Windows copies into no file that is open
    -- A new file is not flushed: no old content depends on it, and a folder full of them would take long.
    wrote, write_err, fd = copy_into(io, source, tmp, again, old ~= nil)
  else
    wrote, write_err = fd_io.write(io, fd, content --[[@as string]], 0)
  end
  local mine = true
  if wrote and fd then
    mine = not old or folder or take_over(io, fd, old, source ~= nil)
    wrote, write_err = fd_io.sync(io, fd)
  end
  local closed, close_err = true, nil
  if fd then
    closed, close_err = io.fs_close(fd)
  end
  if not wrote or not closed or not mine then
    -- `fs_unlink`, not `os.remove`: on Windows `os.remove` cannot delete a read-only temp file, and a stray one
    -- would be left next to the file per attempt.
    pcall(io.fs_unlink, tmp)
    if wrote and closed then
      return instead(io, path, content, "the new file would belong to somebody else")
    end
    return false, "write failed: " .. tostring(write_err or close_err or tmp)
  end
  local renamed, rename_err = retry.run(function()
    if opts.excl then
      return rename_new(io, tmp, path)
    end
    return io.fs_rename(tmp, path)
  end, again)
  if not renamed then
    pcall(io.fs_unlink, tmp)
    local why = "rename failed: " .. tostring(rename_err)
    if folder or disk_full(why:match("^rename failed: (%u+)")) then
      return false, why
    end
    if source and opts.excl then
      return copy_new(io, source, path, why)
    end
    return instead(io, path, content, why)
  end
  return true, nil
end

return M
