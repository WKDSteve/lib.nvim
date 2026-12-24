---@module 'lib.nvim.fs.write.atomic'
--- Byte-exact write that leaves the old or the new content, never an empty or half one: a sibling temp file, flushed,
--- then renamed over the target.
---
--- Unlike `lib.nvim.fs.write.to_file` it appends nothing (a file whose body does not end in a newline stays that
--- way). The temp file is readable for its owner only until it is complete; then it takes over owner and mode of the
--- file it replaces (a private `0600` file is at no moment open to others). It is removed again when any step fails.
---
--- What a rename would change is kept:
---
---   * a link stays a link, and what it points to is written; when nothing is there yet, it is created;
---   * a write-protected file is refused, although a rename would get past the protection;
---   * a file with several hard links, a folder that takes no new file, a rename the system refuses (Windows, while
---     another program holds the file open) and an owner the new file cannot be given to: the file is written in
---     place, with a copy of the old content on the disk until it is done (`lib.nvim.fs.write.in_place`);
---   * a device or a pipe is written to.
---
--- A full disk is never a reason to write in place: the old file stays as it is.

local fd_io = require("lib.nvim.fs.write._fd")
local in_place = require("lib.nvim.fs.write.in_place")

local uv = vim.uv or vim.loop
local WINDOWS = package.config:sub(1, 1) == "\\"

---@class Lib.Fs.AtomicOpts
---@field mkdirp? boolean  Create the parent directory first (default false).
---@field tag? string      Infix of the temp name `<path>.<tag>.<pid>.<hrtime>` (default "atomic-tmp").
---@field tmp_name? fun(path: string): string  Names the temp file instead, for a caller whose temp files are swept by
---  name. It must lie beside `path` (the file behind a link) and be another one with each call.

---The name a link that points to nothing leads to in the end; nil when the links go in a circle.
---@param path string
---@return string|nil
local function follow(path)
  for _ = 1, 40 do
    local target = uv.fs_readlink(path)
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
---@param path string
---@param content string
---@return boolean ok
---@return string|nil err
local function pour(path, content)
  local fd, open_err = uv.fs_open(path, "w", 420)
  if not fd then
    return false, "open failed: " .. tostring(open_err)
  end
  local ok, err = fd_io.write(fd, content, -1)
  local closed, close_err = uv.fs_close(fd)
  if not ok or not closed then
    return false, "write failed: " .. tostring(err or close_err)
  end
  return true, nil
end

---Give the new file the owner and the mode of the one it replaces.
---@param fd integer
---@param old uv.fs_stat.result
---@return boolean ok  # false: it would belong to somebody else
local function take_over(fd, old)
  local made = uv.fs_fstat(fd)
  -- compared with the file just made, not with the user id: a network share may name its own (0 everywhere on Windows)
  if made and (made.uid ~= old.uid or made.gid ~= old.gid) then
    if not uv.fs_fchown(fd, old.uid, old.gid) then
      return false
    end
  end
  pcall(uv.fs_fchmod, fd, old.mode % 4096)
  return true
end

---@param code string|nil
---@return boolean
local function disk_full(code)
  return code == "ENOSPC" or code == "EDQUOT"
end

---@param path string
---@param content string
---@param why string  # the step that failed, or what a rename would do
---@return boolean ok
---@return string|nil err
local function instead(path, content, why)
  local ok, err = in_place(path, content)
  if ok then
    return true, nil
  end
  return false, ("%s (written in place, because: %s)"):format(tostring(err), why)
end

---@param path string
---@param content string
---@param opts? Lib.Fs.AtomicOpts
---@return boolean ok
---@return string|nil err
return function(path, content, opts)
  opts = opts or {}
  if type(path) ~= "string" or path == "" or type(content) ~= "string" then
    return false, "write_atomic needs a path and a string"
  end
  if opts.mkdirp then
    local made, merr = pcall(vim.fn.mkdir, vim.fn.fnamemodify(path, ":h"), "p")
    if not made then
      return false, "mkdir failed: " .. tostring(merr)
    end
  end
  local old = uv.fs_stat(path)
  local folder = old ~= nil and old.type == "directory" -- the rename refuses it
  if old and not folder and old.type ~= "file" then
    return pour(path, content)
  end
  local entry = uv.fs_lstat(path)
  if entry and entry.type == "link" then
    -- A link (a dotfile manager's) stays a link: the rename replaces what it points to.
    local target
    if old then
      target = uv.fs_realpath(path)
      if not target then
        return instead(path, content, "the link cannot be resolved")
      end
    else
      target = follow(path)
      if not target then
        return false, "open failed: the link leads nowhere: " .. path
      end
    end
    path = target
  end
  if old and not folder then
    if uv.fs_access and not uv.fs_access(path, "W") then
      return false, "open failed: the file is write-protected: " .. path
    end
    if (old.nlink or 1) > 1 then
      return instead(path, content, "the file has several names")
    end
  end

  -- Nobody else can read the new content of an existing file before its mode is known to allow it.
  local fd, tmp, open_err, code = fd_io.create(function()
    return opts.tmp_name and opts.tmp_name(path)
      or fd_io.name(path .. "." .. (opts.tag or "atomic-tmp"))
  end, old and 384 or 420) -- 0600, or 0644 less the umask
  if not fd or not tmp then
    local why = "open failed: " .. tostring(open_err)
    if folder or disk_full(code) then
      return false, why
    end
    if old then
      return instead(path, content, why)
    end
    -- a name so long that only the temp name does not fit; everything else fails here the same way
    if in_place(path, content) then
      return true, nil
    end
    return false, why
  end
  local wrote, write_err = fd_io.write(fd, content, 0)
  local mine = true
  if wrote then
    mine = not old or folder or take_over(fd, old)
    wrote, write_err = fd_io.sync(fd)
  end
  local closed, close_err = uv.fs_close(fd)
  if not wrote or not closed or not mine then
    -- `uv.fs_unlink`, not `os.remove`: on Windows `os.remove` cannot delete a read-only temp file, and a stray one
    -- would be left next to the file per attempt.
    pcall(uv.fs_unlink, tmp)
    if wrote and closed then
      return instead(path, content, "the new file would belong to somebody else")
    end
    return false, "write failed: " .. tostring(write_err or close_err or tmp)
  end
  local renamed, rename_err = require("lib.nvim.cross.fs.mutate").rename_file(tmp, path)
  if not renamed then
    pcall(uv.fs_unlink, tmp)
    local why = "rename failed: " .. tostring(rename_err)
    if folder or disk_full(why:match("^rename failed: (%u+)")) then
      return false, why
    end
    return instead(path, content, why)
  end
  return true, nil
end
