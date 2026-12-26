---@module 'lib.nvim.fs.same_file'
--- Are two stat results those of one file? Device and inode alone do not tell: a Lua number holds a whole number
--- exactly only below 2^53, and on Windows many file numbers are larger. They arrive rounded, so two files can show
--- the same one. The answer has three values: yes, no, and nil for "cannot be told".
--- Both results must be read with no move of the file in between: it is not for a result kept from before a move.
--- Read both the same way (both with `stat`, or both with `lstat`): mixed, a link gives false because the types differ.

---From here on a number may stand for several file numbers.
local EXACT = 2 ^ 53

---@param st table
---@return boolean
local function has_birthtime(st)
  return st.birthtime ~= nil and st.birthtime.sec ~= nil and st.birthtime.sec ~= 0
end

---@param x table|nil
---@param y table|nil
---@return boolean
local function same_time(x, y)
  return x ~= nil and y ~= nil and x.sec == y.sec and x.nsec == y.nsec
end

---The path as the disk names it, with "/" on Windows; the last name of a link is kept as given (two links to one
---target are two links). nil when it cannot be resolved.
---@param path any
---@param is_link boolean
---@param windows boolean
---@return string|nil resolved
---@return string|nil name  the given name of a link
local function resolve(path, is_link, windows)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  local uv = vim.uv or vim.loop
  local resolved, name
  if is_link then
    local dir
    dir, name = (windows and path:gsub("\\", "/") or path):match("^(.*)/([^/]+)/*$")
    local real = dir
      and uv.fs_realpath(dir == "" and "/" or (dir:match("^%a:$") and dir .. "/" or dir))
    resolved = real and (real:gsub("[/\\]+$", "") .. "/" .. name) or nil
  else
    resolved = uv.fs_realpath(path)
  end
  if resolved and windows then
    resolved = resolved:gsub("\\", "/")
  end
  return resolved, name
end

---@param path string
---@return string|nil  nil: its case cannot be folded here (not ASCII, in a fast event)
local function fold(path)
  if not path:find("[\128-\255]") then
    return path:lower()
  end
  if vim.in_fast_event() then
    return nil
  end
  return vim.fn.tolower(path)
end

---The file numbers are rounded and everything else is equal: what the two paths say.
---@param a uv.fs_stat.result
---@param b uv.fs_stat.result
---@return boolean|nil same
---@return string|nil why
local function by_path(a, b, path_a, path_b)
  local windows = require("lib.nvim.cross.platform.is_windows")()
  local is_link = a.type == "link"
  local x, name_x = resolve(path_a, is_link, windows)
  local y, name_y = resolve(path_b, is_link, windows)
  if not x or not y then
    return nil, "the file number is rounded, and no resolved path for both"
  end
  if x == y then
    return true
  end
  -- two resolved paths prove two files only where a file with one name has one path: a local drive of Windows.
  -- A network share reports one name also for a hard link and has several paths, Linux and WSL have bind mounts and
  -- drives mounted twice, macOS may keep the case as typed.
  if not windows then
    return nil, "the file number is rounded, and two paths may name one file on this system"
  end
  if not x:find("^%a:/") or not y:find("^%a:/") then
    return nil, "the file number is rounded, and a path is not on a local drive"
  end
  if a.nlink ~= 1 or b.nlink ~= 1 then
    return nil, "the file number is rounded, and the file has several names"
  end
  -- the name of a link is as given: a short name, or a dot or blank at the end, names the same entry
  for _, name in ipairs({ name_x, name_y }) do
    if name:find("~", 1, true) or name:find("[. ]$") then
      return nil, "the file number is rounded, and a name may be another spelling"
    end
  end
  local fx, fy = fold(x), fold(y)
  if not fx or not fy or fx == fy then
    return nil, "the file number is rounded, and the paths differ in case only"
  end
  return false
end

---@param a uv.fs_stat.result|nil  from `fs_stat`, `fs_lstat` or `fs_fstat`
---@param b uv.fs_stat.result|nil
---@param path_a? string  the path `a` was read at, with no move since
---@param path_b? string  the path `b` was read at
---@return boolean|nil same  nil: it cannot be told; the caller takes the answer that loses nothing
---@return string|nil why    why it cannot be told
return function(a, b, path_a, path_b)
  if not a or not b then
    return nil, "a stat result is missing"
  end
  if a.type ~= b.type or a.dev ~= b.dev then
    return false
  end
  local x, y = a.ino, b.ino
  -- a file system without file numbers gives 0 for every file
  if not x or not y or x == 0 or y == 0 then
    return nil, "no file number"
  end
  -- rounding maps one number to one value: two values are two numbers
  if x ~= y then
    return false
  end
  if math.abs(x) < EXACT then
    return true
  end
  if not has_birthtime(a) or not has_birthtime(b) then
    return nil, "the file number is rounded and there is no creation time"
  end
  if not same_time(a.birthtime, b.birthtime) then
    return false
  end
  -- not `ctime` and not `nlink`: a rename and a hard link change them
  if a.size ~= b.size or not same_time(a.mtime, b.mtime) then
    return nil, "the file number is rounded, and size or modification time differ"
  end
  -- all equal is no proof: files made one after the other can agree in every field
  return by_path(a, b, path_a, path_b)
end
