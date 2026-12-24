---@module 'lib.nvim.fs.complete_path'
--- Completion candidates for a path as typed on the command line.
---
--- The names come straight from the directory listing (`uv.fs_scandir`) and are compared as plain
--- text. `vim.fn.getcompletion(lead, "file")` and `vim.fn.glob(lead .. "*")` read the lead as a
--- wildcard pattern instead, so a real name with a special character in it is not taken literally.
---
--- Otherwise the answer is that of `getcompletion`: sorted, directories with a trailing separator,
--- dot names only for a lead that asks for them, letter case as 'fileignorecase' /
--- 'wildignorecase' say, links to nowhere left out.
---
--- At the start of the lead `~`, `$NAME`, `${NAME}` and `%NAME%` stand for what
--- `lib.nvim.cross.fs.expand_path` makes of them. `~` and a named root (`lib.nvim.fs.roots`) stay
--- in the candidates as typed; another variable comes back expanded, as from `getcompletion`.
---
--- On Windows `C:x` is `x` in the current directory of drive C, and `\ ` is an escaped blank if that
--- completes to something, else a separator before a name that starts with a blank.

local core = require("lib.nvim.fs.complete_path.core")
local is_windows = require("lib.nvim.cross.platform.is_windows")

local uv = vim.uv or vim.loop

---@internal
---@param s string
---@return string
local function lower(s)
  return s:find("[\128-\255]") and vim.fn.tolower(s) or s:lower()
end

---@internal
---@param s string
---@return string
local function upper(s)
  return s:find("[\128-\255]") and vim.fn.toupper(s) or s:upper()
end

---@internal
---@param dir string
---@return {name: string, kind: string}[]|nil entries nil if `dir` cannot be listed
local function read(dir)
  local handle = uv.fs_scandir(dir)
  if not handle then
    return nil
  end
  local entries = {}
  while true do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then
      return entries
    end
    entries[#entries + 1] = { name = name, kind = kind }
  end
end

---@internal
--- What an entry is that the listing does not say: a link counts as what it leads to.
---@param dir string
---@param name string
---@return string|nil
local function kind_of(dir, name)
  local stat = uv.fs_stat(dir .. "/" .. name)
  return stat and stat.type
end

--- Complete `lead` from the file system. Never raises; what cannot be listed completes to nothing.
---@param lead string the path as typed so far
---@param kind? "file"|"dir" "file" (default): files and directories; "dir": directories only
---@return string[]
return function(lead, kind)
  if type(lead) ~= "string" or lead:find("\0", 1, true) then
    return {}
  end
  local windows = is_windows()
  local ignore_case = vim.o.fileignorecase
  return core.complete(lead, {
    windows = windows,
    dirs_only = kind == "dir",
    read = read,
    kind = kind_of,
    fold = (ignore_case or vim.o.wildignorecase or windows) and lower or nil,
    -- 0.13 orders file names folded to lower case, older versions to upper case
    order = ignore_case and (vim.fn.has("nvim-0.13") == 1 and lower or upper) or nil,
  })
end
