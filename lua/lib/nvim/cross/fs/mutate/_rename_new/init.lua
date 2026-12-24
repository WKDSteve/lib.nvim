---@module 'lib.nvim.cross.fs.mutate._rename_new'
--- A rename that only takes a free name (`excl` of `mutate.rename_file` and `mutate.copy_file`). libuv's rename
--- replaces what is there, and looking first leaves a moment in which something can turn up.
---
---   * A file gets the new name as a second one (a hard link, which never replaces anything), then loses the old one.
---     NTFS has hard links too, so Windows goes the same way.
---   * Where there is no hard link (FAT, some network shares, a file of somebody else) and for a symlink, the name is
---     taken first with an empty file: the exclusive open succeeds only for a free name, and from then on it is ours.
---     The rename then replaces that empty file, unless somebody has written into it by then.
---   * A folder has no hard links either: an empty folder takes the name, and a rename replaces a folder only while
---     it is empty. Windows replaces no folder, so there the rename alone does it.
---   * `Foo` to `foo` where the file system ignores case: the name is there, but it is the file's own, and nobody else
---     can take it. A plain rename.

local respelling = require("lib.nvim.cross.fs.mutate._respelling")

local WINDOWS = package.config:sub(1, 1) == "\\"

---Whether the name is still held by the empty file or folder made here, not by something of somebody else.
---@param io table
---@param to string
---@param folder boolean
---@param claim uv.fs_stat.result|nil
---@return boolean still_ours
local function is_claim(io, to, folder, claim)
  local now = io.fs_lstat(to)
  return now ~= nil
    and claim ~= nil
    and now.ino == claim.ino
    and now.dev == claim.dev
    and (folder or now.size == 0)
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
      local now = io.fs_lstat(to)
      if now and now.ino == st.ino and now.dev == st.dev then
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
  local fd, made
  if folder then
    made, err, code = io.fs_mkdir(to, 448) -- 0700
  else
    fd, err, code = io.fs_open(to, "wx", 384) -- 0600
    made = fd ~= nil
  end
  if not made then
    return nil, code == "EEXIST" and taken or err, code
  end
  local claim = io.fs_lstat(to)
  if fd then
    io.fs_close(fd)
  end
  if not is_claim(io, to, folder, claim) then
    return nil, taken, "EEXIST"
  end
  local renamed
  renamed, err, code = io.fs_rename(from, to)
  if renamed then
    return true
  end
  if is_claim(io, to, folder, claim) then
    local remove = folder and io.fs_rmdir or io.fs_unlink
    remove(to)
  end
  if code == "ENOTEMPTY" then
    return nil, taken, "EEXIST" -- somebody has put something into the folder
  end
  return nil, err, code
end
