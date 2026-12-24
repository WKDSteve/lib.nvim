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

local expand_path = require("lib.nvim.cross.fs.expand_path")
local is_windows = require("lib.nvim.cross.platform.is_windows")
local roots = require("lib.nvim.fs.roots")

local uv = vim.uv or vim.loop

local REFS = { "^~$", "^%$[%w_]+$", "^%${[%w_]+}$", "^%%[%w_]+%%$" }

---@internal
--- What `part`, the first component of a lead, stands for; nil for an ordinary name.
---@param part string
---@return string|nil
local function reference(part)
  for _, pattern in ipairs(REFS) do
    if part:find(pattern) then
      local value = expand_path(part)
      return value ~= part and value or nil
    end
  end
  return nil
end

---@internal
--- 0.13 orders file names folded to lower case, older versions to upper case.
---@param s string
---@return string
local function order_key(s)
  local up = vim.fn.has("nvim-0.13") == 0
  if s:find("[\128-\255]") then
    return up and vim.fn.toupper(s) or vim.fn.tolower(s)
  end
  return up and s:upper() or s:lower()
end

---@internal
---@param s string
---@return string
local function lower(s)
  return s:find("[\128-\255]") and vim.fn.tolower(s) or s:lower()
end

---@internal
--- The entries of `dir` that start with `partial`, directories with `sep` behind them.
---@param dir string
---@param partial string
---@param dirs_only boolean
---@param sep string
---@return string[]|nil names nil if `dir` cannot be listed
local function names_in(dir, partial, dirs_only, sep)
  local handle = uv.fs_scandir(dir)
  if not handle then
    return nil
  end
  local ignore_case = vim.o.fileignorecase
  local fold = ignore_case or vim.o.wildignorecase or is_windows()
  local want = fold and lower(partial) or partial
  local dotted = partial:sub(1, 1) == "."

  local found = {}
  local function add(name, kind)
    if name:sub(1, 1) == "." and not dotted then
      return
    end
    if (fold and lower(name) or name):sub(1, #want) ~= want then
      return
    end
    if kind ~= "file" and kind ~= "directory" then
      -- a link, or a file system that does not say
      local stat = uv.fs_stat(dir .. "/" .. name)
      kind = stat and stat.type
    end
    if kind == "directory" or (kind and not dirs_only) then
      found[#found + 1] = {
        key = ignore_case and order_key(name) or name,
        text = name .. (kind == "directory" and sep or ""),
      }
    end
  end

  add(".", "directory")
  add("..", "directory")
  while true do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    add(name, kind)
  end

  table.sort(found, function(a, b)
    if a.key ~= b.key then
      return a.key < b.key
    end
    return a.text < b.text
  end)
  return vim.tbl_map(function(it)
    return it.text
  end, found)
end

---@internal
---@param lead string
---@param dirs_only boolean
---@param literal boolean the start of `lead` is a name, whatever it looks like
---@return string[]
local function candidates(lead, dirs_only, literal)
  local windows = is_windows()
  local head, partial = lead:match(windows and "^(.*[/\\])([^/\\]*)$" or "^(.*/)([^/]*)$")

  if not head then
    local value = not literal and reference(lead)
    local stat = value and uv.fs_stat(value)
    if stat then
      if stat.type == "directory" then
        return { (value:gsub("/$", "")) .. "/" }
      end
      return dirs_only and {} or { value }
    end
    return names_in(".", lead, dirs_only, "/") or {}
  end

  local dir, shown = head, head
  if not literal then
    local first, rest = head:match(windows and "^([^/\\]*)(.*)$" or "^([^/]*)(.*)$")
    local value = reference(first)
    if value then
      dir = value:gsub("/$", "") .. rest
      shown = (first == "~" or roots.match(first)) and head or dir
    end
  end

  local sep = head:sub(-1)
  local names = names_in(dir, partial, dirs_only, sep)
  if not names and not literal then
    -- a variable further back, where no directory has that very name
    dir = expand_path(head)
    shown = dir
    names = names_in(dir, partial, dirs_only, sep)
  end
  return vim.tbl_map(function(name)
    return shown .. name
  end, names or {})
end

--- Complete `lead` from the file system. Never raises; what cannot be listed completes to nothing.
---@param lead string the path as typed so far
---@param kind? "file"|"dir" "file" (default): files and directories; "dir": directories only
---@return string[]
return function(lead, kind)
  if type(lead) ~= "string" or lead:find("\0", 1, true) then
    return {}
  end
  local dirs_only = kind == "dir"
  local out = candidates(lead, dirs_only, false)
  if #out == 0 and not is_windows() and lead:find("\\", 1, true) then
    -- `my\ dir`: no such name, so the backslash is the escape of the command line
    out = candidates((lead:gsub("\\(.)", "%1")), dirs_only, lead:sub(1, 1) == "\\")
  end
  return out
end
