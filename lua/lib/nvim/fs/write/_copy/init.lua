---@module 'lib.nvim.fs.write._copy'
--- `lib.nvim.cross.fs.mutate.copy_file`: the write of `fs.write._replace`, with a file as its content.

local io = require("lib.nvim.fs.write._io")
local replace = require("lib.nvim.fs.write._replace").write
local retry = require("lib.nvim.cross.fs.mutate._retry")
local same_file = require("lib.nvim.fs.same_file")

local uv = vim.uv or vim.loop

local TAG = "copy-tmp"

---The error as libuv would give it: its code in front, which callers look at, and the target for the temp file.
---@param err string|nil
---@return string
local function libuv_style(err)
  local text = tostring(err)
    :gsub("%." .. vim.pesc(TAG) .. "%.%d+%.%d+(%)?)$", "%1")
    :gsub("^%l+ failed: (E%u+: )", "%1")
  if text:match("^E%u+: ") then
    return text
  end
  local code = text:match("%f[%w](E%u+): ")
  return code and code .. ": " .. text or text
end

---@param src string
---@param dst string
---@param opts Lib.Cross.Fs.Mutate.TargetOpts
---@return boolean ok
---@return string|nil err
return function(src, dst, opts)
  local names = (": %s -> %s"):format(src, dst)
  local fd
  local opened, open_err = retry.run(function()
    local err
    fd, err = io.fs_open(src, "r", 0)
    return fd ~= nil, err
  end, opts)
  if not opened then
    return false, open_err
  end
  local ran, ok, err = pcall(function()
    local stat, stat_err = io.fs_fstat(fd)
    if not stat then
      return false, stat_err
    end
    local old = not opts.excl and io.fs_stat(dst) or nil
    if stat.type == "directory" or (old and old.type == "directory") then
      return false, "EISDIR: illegal operation on a directory" .. names
    end
    if old and old.type ~= "file" then
      return false, "EINVAL: the target is no plain file" .. names
    end
    if old then
      -- File numbers of Windows arrive rounded, so "cannot be told" is common for two different files: refusing it
      -- would fail ordinary copies. Copying then loses nothing even if the two are one after all, since neither way
      -- of `replace` empties the target first (a temp file renamed over it, or the same bytes written over
      -- themselves). A file with several names is the exception: there a hard link of the source may be meant.
      local same = same_file(stat, old, src, dst)
      -- one resolved path is one file, also where the stat results alone cannot say (no creation time)
      local resolved = same == nil and uv.fs_realpath(src)
      if same or (resolved and resolved == uv.fs_realpath(dst)) then
        return false, "EINVAL: source and target are the same file" .. names
      end
      if same == nil and ((stat.nlink or 1) > 1 or (old.nlink or 1) > 1) then
        return false,
          "EINVAL: source and target may be the same file (several names, not told apart)" .. names
      end
    end
    local source = { path = src, fd = fd, stat = stat, size = stat.size }
    return replace(io, dst, source, { tag = TAG, retry = opts, excl = opts.excl })
  end)
  io.fs_close(fd)
  if not ran then
    error(ok, 0)
  end
  if ok then
    return true, nil
  end
  err = libuv_style(err)
  if opts.excl and err:match("^EEXIST: ") then
    err = "EEXIST: file already exists" .. names
  end
  return false, err
end
