---@module 'lib.nvim.fs.write._replace'
--- The write behind `fs.write.atomic` and `fs.write.async`: every decision is made here, once (what they are is said
--- at `atomic`). The caller says through `io` (`fs.write._io`) whether a step waits or suspends (`fs.write._aio`).

local fd_io = require("lib.nvim.fs.write._fd")
local in_place = require("lib.nvim.fs.write.in_place")
local mutate = require("lib.nvim.cross.fs.mutate")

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

---Give the new file the owner and the mode of the one it replaces.
---@param io Lib.Fs.Write.Io
---@param fd integer
---@param old uv.fs_stat.result
---@return boolean ok  # false: it would belong to somebody else
local function take_over(io, fd, old)
  local made = io.fs_fstat(fd)
  -- compared with the file just made, not with the user id: a network share may name its own (0 everywhere on Windows)
  if made and (made.uid ~= old.uid or made.gid ~= old.gid) then
    if not io.fs_fchown(fd, old.uid, old.gid) then
      return false
    end
  end
  pcall(io.fs_fchmod, fd, old.mode % 4096)
  return true
end

---@param code string|nil
---@return boolean
local function disk_full(code)
  return code == "ENOSPC" or code == "EDQUOT"
end

---@param io Lib.Fs.Write.Io
---@param path string
---@param content string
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

---@param io Lib.Fs.Write.Io
---@param path string
---@param content string
---@param opts? Lib.Fs.AtomicOpts|{ mode?: integer }  # `mode`: of a file that is not there yet (0644)
---@return boolean ok
---@return string|nil err
function M.write(io, path, content, opts)
  opts = opts or {}
  local mode = opts.mode or 420 -- less the umask
  if type(path) ~= "string" or path == "" or type(content) ~= "string" then
    return false, "write_atomic needs a path and a string"
  end
  if opts.mkdirp then
    local made, merr = pcall(vim.fn.mkdir, vim.fn.fnamemodify(path, ":h"), "p")
    if not made then
      return false, "mkdir failed: " .. tostring(merr)
    end
  end
  local old = io.fs_stat(path)
  local folder = old ~= nil and old.type == "directory" -- the rename refuses it
  if old and not folder and old.type ~= "file" then
    return pour(io, path, content)
  end
  local entry = io.fs_lstat(path)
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
      return false, "open failed: the file is write-protected: " .. path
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
    -- a name so long that only the temp name does not fit; everything else fails here the same way
    if in_place(path, content, io, mode) then
      return true, nil
    end
    return false, why
  end
  local wrote, write_err = fd_io.write(io, fd, content, 0)
  local mine = true
  if wrote then
    mine = not old or folder or take_over(io, fd, old)
    wrote, write_err = fd_io.sync(io, fd)
  end
  local closed, close_err = io.fs_close(fd)
  if not wrote or not closed or not mine then
    -- `fs_unlink`, not `os.remove`: on Windows `os.remove` cannot delete a read-only temp file, and a stray one
    -- would be left next to the file per attempt.
    pcall(io.fs_unlink, tmp)
    if wrote and closed then
      return instead(io, path, content, "the new file would belong to somebody else")
    end
    return false, "write failed: " .. tostring(write_err or close_err or tmp)
  end
  local renamed, rename_err = mutate.retry(function()
    return io.fs_rename(tmp, path)
  end, { wait = io.wait })
  if not renamed then
    pcall(io.fs_unlink, tmp)
    local why = "rename failed: " .. tostring(rename_err)
    if folder or disk_full(why:match("^rename failed: (%u+)")) then
      return false, why
    end
    return instead(io, path, content, why)
  end
  return true, nil
end

return M
