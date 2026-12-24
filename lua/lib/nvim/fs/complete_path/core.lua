---@module 'lib.nvim.fs.complete_path.core'
--- The part of `lib.nvim.fs.complete_path` that asks nobody: the system, the directory reader and the
--- case rules are handed in, so the Windows rules can be checked on any system.

local expand_path = require("lib.nvim.cross.fs.expand_path")
local roots = require("lib.nvim.fs.roots")

local M = {}

---@class Lib.Fs.CompletePath.Env
---@field windows boolean the backslash separates, drives exist
---@field dirs_only boolean
---@field read fun(dir: string): {name: string, kind: string}[]|nil the entries of `dir`
---@field kind fun(dir: string, name: string): string|nil what an entry is that is neither "file" nor "directory"; nil for a link to nowhere
---@field fold? fun(s: string): string applied to both sides before names are matched
---@field order? fun(s: string): string key names are sorted by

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
--- `path`, which starts with a name of the current directory, so that `M.resolve` takes it for that name:
--- a folder called `$NAME` becomes `./$NAME/`, as `$NAME/` is what the variable stands for.
---@param path string
---@param windows boolean
---@return string
local function as_name(path, windows)
  return reference(path:match(windows and "^[^/\\]*" or "^[^/]*")) and "./" .. path or path
end

--- The path that `typed` means, by the rules of the completion, so that a candidate names its own file.
---
--- `~` or a variable as the first component is replaced. Behind it (or from the start, when there is
--- none) a part that exists as written stays as written: `/dir/$NAME/new.txt` is in the folder `$NAME`
--- if `/dir` has one. Variables in the rest are expanded.
---@param typed string
---@param env { windows: boolean, exists: fun(path: string): boolean }
---@return string
function M.resolve(typed, env)
  if not typed:find("[$%%]") then
    return expand_path(typed)
  end
  local first, rest = typed:match(env.windows and "^([^/\\]*)(.*)$" or "^([^/]*)(.*)$")
  local base = reference(first)
  if not base then
    base, rest = "", typed
  end
  local known = rest
  while known and base .. known ~= "" do
    if env.exists(base .. known) then
      return base .. known .. expand_path(rest:sub(#known + 1))
    end
    known = known:match(env.windows and "^(.*)[/\\]" or "^(.*)/")
  end
  return base .. expand_path(rest)
end

--- Cut `lead` into the directory part as typed, separator included, and the start of a name.
--- On Windows `C:x` is `x` in the current directory of drive C, so its directory part is `C:`.
---@param lead string
---@param windows boolean
---@return string head "" when there is none
---@return string partial
function M.split(lead, windows)
  local head, partial = lead:match(windows and "^(.*[/\\])([^/\\]*)$" or "^(.*/)([^/]*)$")
  if not head and windows then
    head, partial = lead:match("^(%a:)(.*)$")
  end
  return head or "", partial or lead
end

---@internal
--- The entries of `dir` that start with `partial`, directories with `sep` behind them.
---@param dir string
---@param partial string
---@param sep string
---@param env Lib.Fs.CompletePath.Env
---@return string[]|nil names nil if `dir` cannot be listed
local function names_in(dir, partial, sep, env)
  local entries = env.read(dir)
  if not entries then
    return nil
  end
  local want = env.fold and env.fold(partial) or partial
  local dotted = partial:sub(1, 1) == "."

  local found = {}
  local function add(name, kind)
    if name:sub(1, 1) == "." and not dotted then
      return
    end
    if (env.fold and env.fold(name) or name):sub(1, #want) ~= want then
      return
    end
    if kind ~= "file" and kind ~= "directory" then
      kind = env.kind(dir, name)
    end
    if kind == "directory" or (kind and not env.dirs_only) then
      found[#found + 1] = {
        key = env.order and env.order(name) or name,
        text = name .. (kind == "directory" and sep or ""),
      }
    end
  end

  add(".", "directory")
  add("..", "directory")
  for _, entry in ipairs(entries) do
    add(entry.name, entry.kind)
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
--- The directory `head` names, and how the candidates in it start.
---@param head string not empty
---@param literal boolean the start of `head` is a name, whatever it looks like
---@param windows boolean
---@return string dir
---@return string shown
local function directory(head, literal, windows)
  if windows and head:find("^%a:$") then
    return head .. ".", head -- `C:` alone would be the drive itself, not its current directory
  end
  if not literal then
    local first, rest = head:match(windows and "^([^/\\]*)(.*)$" or "^([^/]*)(.*)$")
    local value = reference(first)
    if value then
      local dir = value:gsub("/$", "") .. rest
      return dir, (first == "~" or roots.match(first)) and head or dir
    end
  end
  return head, head
end

---@internal
--- The candidates for `lead` as it stands, no backslash in it an escape.
---@param lead string
---@param env Lib.Fs.CompletePath.Env
---@param literal boolean the start of `lead` is a name, whatever it looks like
---@return string[]
local function plain(lead, env, literal)
  local head, partial = M.split(lead, env.windows)

  if head == "" then
    local value = not literal and reference(lead)
    if value and env.read(value) then
      return { (value:gsub("/$", "")) .. "/" }
    elseif value and not env.dirs_only then
      local parent, name = M.split(value, env.windows)
      for _, entry in ipairs(env.read(parent) or {}) do
        if entry.name == name then
          return { value }
        end
      end
    end
    return vim.tbl_map(function(name)
      return as_name(name, env.windows)
    end, names_in(".", lead, "/", env) or {})
  end

  local dir, shown = directory(head, literal, env.windows)
  local sep = head:match("[/\\]$") or "/"
  local names = names_in(dir, partial, sep, env)
  local expanded = not names and not literal and expand_path(head)
  if expanded and expanded ~= head then
    -- a variable further back, where no directory has that very name
    shown = expanded
    names = names_in(expanded, partial, sep, env)
  end
  local out = vim.tbl_map(function(name)
    return literal and as_name(shown .. name, env.windows) or shown .. name
  end, names or {})
  if env.windows and lead:find("^%a:$") and env.read(lead .. "/") then
    table.insert(out, 1, lead .. "/")
  end
  return out
end

---@internal
--- On Windows `\ ` is the blank the command line escapes, or a separator before a name that starts
--- with one. Each is read as the blank first; as the separator only where a directory stands before it.
---@param done string what is decided
---@param rest string
---@param env Lib.Fs.CompletePath.Env
---@return string[]
local function windows_blanks(done, rest, env)
  local at = rest:find("\\ ", 1, true)
  if not at then
    return plain(done .. rest, env, false)
  end
  local before, after = done .. rest:sub(1, at - 1), rest:sub(at + 2)
  local out = windows_blanks(before .. " ", after, env)
  if #out == 0 and env.read((directory(before .. "\\", false, true))) then
    out = windows_blanks(before .. "\\ ", after, env)
  end
  return out
end

--- Complete `lead`.
---@param lead string
---@param env Lib.Fs.CompletePath.Env
---@return string[]
function M.complete(lead, env)
  if env.windows then
    return windows_blanks("", lead, env)
  end
  local out = plain(lead, env, false)
  if #out == 0 and lead:find("\\ ", 1, true) then
    -- `my\ dir`: no such name, so the backslash is the escape of the command line
    out = plain((lead:gsub("\\ ", " ")), env, false)
  end
  if #out == 0 and lead:find("\\", 1, true) then
    out = plain((lead:gsub("\\(.)", "%1")), env, lead:sub(1, 1) == "\\")
  end
  return out
end

return M
