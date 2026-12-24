---@module 'lib.nvim.cross.fs.mutate._respelling'
--- Is `to` the name `from` has already, in other upper and lower case? Where the file system ignores case (Windows,
--- macOS by default) `Foo.txt` and `foo.txt` are one entry of the folder: renaming one to the other replaces nothing,
--- although the target is there.
---
--- Device and inode alone do not tell. Under Linux `Foo` and `foo` can be two hard links of one file, and a Lua number
--- does not hold every file number of Windows exactly. So the folder is listed as well: there has to be one entry of
--- that name, not two. In doubt the answer is no.

local WINDOWS = package.config:sub(1, 1) == "\\"
local SPLIT = WINDOWS and "^(.-)([^/\\]+)[/\\]*$" or "^(.-)([^/]+)/*$"

---Both directions, because some letters meet in one of them only (the two small sigmas in the capital one).
---@param a string
---@param b string
---@return boolean
local function same_letters(a, b)
  return vim.fn.tolower(a) == vim.fn.tolower(b) or vim.fn.toupper(a) == vim.fn.toupper(b)
end

---@param io table  # libuv, or `lib.nvim.fs.write._io`
---@param from string
---@param to string
---@return boolean
return function(io, from, to)
  local from_dir, from_name = from:match(SPLIT)
  local to_dir, to_name = to:match(SPLIT)
  if
    not from_name
    or not to_name
    or from_name == to_name
    or not same_letters(from_name, to_name)
  then
    return false
  end
  local a, b = io.fs_lstat(from), io.fs_lstat(to)
  if not a or not b or a.dev ~= b.dev or a.ino ~= b.ino or a.type ~= b.type then
    return false
  end
  local dir = io.fs_realpath(from_dir == "" and "." or from_dir)
  if not dir or dir ~= io.fs_realpath(to_dir == "" and "." or to_dir) then
    return false
  end
  local entries = io.fs_scandir(dir)
  local found = 0
  while entries do
    local name = io.fs_scandir_next(entries)
    if not name then
      break
    end
    if same_letters(name, to_name) then
      found = found + 1
    end
  end
  return found == 1
end
