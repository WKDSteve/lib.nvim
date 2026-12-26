---@module 'lib.nvim.cross.fs.mutate._rename_new'
--- A rename that only takes a free name (`excl` of `mutate.rename_file` and `mutate.copy_file`). libuv's rename
--- replaces what is there, and looking first leaves a moment in which something can turn up.
---
---   * A file gets the new name as a second one (a hard link, which never replaces anything), then loses the old one.
---     NTFS has hard links too, so Windows goes the same way.
---   * Where there is no hard link (FAT, some network shares, a file of somebody else) and for a symlink, the name is
---     taken first with an empty file: the exclusive open succeeds only for a free name, and from then on it is ours.
---     A mark is written into it: the rename then replaces that file, unless it does not hold the mark any more.
---   * A folder has no hard links either: an empty folder takes the name, and a rename replaces a folder only while
---     it is empty. Windows replaces no folder, so there the rename alone does it.
---   * `Foo` to `foo` where the file system ignores case: the name is there, but it is the file's own, and nobody else
---     can take it. A plain rename.

local respelling = require("lib.nvim.cross.fs.mutate._respelling")
local same_file = require("lib.nvim.fs.same_file")

local WINDOWS = package.config:sub(1, 1) == "\\"

---The text that marks the empty file as ours. File numbers and times cannot: Windows' numbers are often rounded, and
---files made right after each other agree in every time.
---@return string
local function new_mark()
  local uv = vim and (vim.uv or vim.loop)
  return ("claim %s %s\n"):format(
    tostring({}),
    tostring(uv and uv.hrtime and uv.hrtime() or os.clock())
  )
end

---@param io table
---@param path string
---@param mark string
---@return boolean holds  whether `path` is a file with exactly this text
local function holds(io, path, mark)
  local st = io.fs_lstat(path)
  if not st or st.type ~= "file" or st.size ~= #mark then
    return false
  end
  local fd = io.fs_open(path, "r", 0)
  if not fd then
    return false
  end
  local text = io.fs_read(fd, #mark, 0)
  io.fs_close(fd)
  return text == mark
end

---Whether the name is still held by the empty folder made here, not by something of somebody else. A folder is only
---taken this way outside of Windows, and only replaced or removed while it is empty.
---@param io table
---@param to string
---@param claim uv.fs_stat.result|nil
---@return boolean still_ours
local function is_folder_claim(io, to, claim)
  local now = io.fs_lstat(to)
  return now ~= nil and claim ~= nil and now.ino == claim.ino and now.dev == claim.dev
end

---@param io table  # libuv, or `lib.nvim.fs.write._io`
---@param from string
---@param to string
---@return boolean|nil ok
---@return string|nil err  # "EEXIST: …" when `to` is there, be it a link that points to nothing
---@return string|nil code
return function(io, from, to)
  local taken = ("EEXIST: file already exists: %s -> %s"):format(from, to)
  local st, err, code = io.fs_lstat(from)
  if not st then
    return nil, err, code
  end
  if io.fs_lstat(to) then
    if respelling(io, from, to) then
      return io.fs_rename(from, to)
    end
    return nil, taken, "EEXIST"
  end
  -- not for a symlink: macOS would link what it points to
  if st.type == "file" then
    local linked, _, link_code = io.fs_link(from, to)
    if linked then
      local gone, gone_err, gone_code = io.fs_unlink(from)
      if gone or gone_code == "ENOENT" then -- gone already: the new name is the only one left
        if WINDOWS then
          -- the mark "read-only" belongs to the file, and removing one name may have taken it off
          pcall(io.fs_chmod, to, st.mode % 4096)
        end
        return true
      end
      -- the second name is taken back only while both names are surely one file: what turned up there instead, or a
      -- file that lost the old name meanwhile, stays
      local old, now = io.fs_lstat(from), io.fs_lstat(to)
      -- removing a name of a file that has two or more loses nothing, so "cannot be told" is good enough then
      if old and now and (now.nlink or 0) > 1 and same_file(old, now, from, to) ~= false then
        io.fs_unlink(to)
      end
      return nil, gone_err, gone_code
    end
    if link_code == "EEXIST" then
      return nil, taken, "EEXIST"
    end
  end

  local folder = st.type == "directory"
  if folder and WINDOWS then
    return io.fs_rename(from, to)
  end
  local claim, mark
  if folder then
    local made
    made, err, code = io.fs_mkdir(to, 448) -- 0700
    if not made then
      return nil, code == "EEXIST" and taken or err, code
    end
    claim = io.fs_lstat(to)
  else
    local fd
    fd, err, code = io.fs_open(to, "wx", 384) -- 0600
    if not fd then
      return nil, code == "EEXIST" and taken or err, code
    end
    mark = new_mark()
    local written
    written, err, code = io.fs_write(fd, mark, 0)
    io.fs_close(fd)
    if written ~= #mark then
      io.fs_unlink(to)
      return nil, err or "ENOSPC: the name could not be taken: " .. to, code or "ENOSPC"
    end
  end
  local function still_ours()
    if folder then
      return is_folder_claim(io, to, claim)
    end
    return holds(io, to, mark)
  end
  if not still_ours() then
    return nil, taken, "EEXIST"
  end
  local renamed
  renamed, err, code = io.fs_rename(from, to)
  if renamed then
    return true
  end
  if still_ours() then
    local remove = folder and io.fs_rmdir or io.fs_unlink
    remove(to)
  end
  if code == "ENOTEMPTY" then
    return nil, taken, "EEXIST" -- somebody has put something into the folder
  end
  return nil, err, code
end
