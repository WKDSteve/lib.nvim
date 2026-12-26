---@module 'lib.nvim.fs.same_file'
--- Are two stat results those of one file? Device and inode alone do not tell: a Lua number holds a whole number
--- exactly only below 2^53, and on Windows many file numbers are larger. They arrive rounded, so two files can show
--- the same one. The answer has three values: yes, no, and nil for "cannot be told".
--- Both results must be read with no move of the file in between: it is not for a result kept from before a move.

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

---@param a uv.fs_stat.result|nil  from `fs_stat`, `fs_lstat` or `fs_fstat`
---@param b uv.fs_stat.result|nil
---@return boolean|nil same  nil: it cannot be told; the caller takes the answer that loses nothing
---@return string|nil why    why it cannot be told
return function(a, b)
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
  return true
end
