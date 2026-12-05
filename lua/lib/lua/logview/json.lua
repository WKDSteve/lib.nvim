---@module 'lib.lua.logview.json'
--- JSON for the reading copy: the one place the core touches a JSON decoder.
---
--- `encode` writes a value with its object keys sorted, by `lib.lua.json.encode`
--- (pure): the same value gives the same text in every VM. A text that is shown
--- (a filled Serilog template, the brief of a value) or compared (the key of a
--- folded repeat) goes through here. A table is a list when its keys are
--- 1..n; an empty table is `[]`, unless it carries Neovim's empty-dict marker
--- (`vim.empty_dict()`), then `{}`.
---
--- `decode` parses JSON text. lib.lua has no JSON parser of its own, so it asks
--- `M.decoder`: by default `vim.json.decode`, which Neovim has and which the
--- `vim` shim of a browser Lua (casedesk-web) provides; a host without either
--- sets `M.decoder` to its own function. A JSON `null` decodes to the decoder's
--- null value: test it with `is_null`, which knows `vim.NIL` and
--- `lib.lua.null.NULL`.
---
--- This module reads the global `vim` only through `rawget(_G, "vim")`: the
--- other modules of `lib.lua.logview` do not touch `vim` at all.

local encode_mod = require("lib.lua.json.encode")
local null = require("lib.lua.null")

local M = {}

--- The global `vim`, when the host has one (Neovim, a browser shim).
---@return table|nil
local function host_vim()
  local v = rawget(_G, "vim")
  return type(v) == "table" and v or nil
end

--- The JSON parser `decode` uses; nil: `vim.json.decode` of the host.
---@type (fun(text: string): any)|nil
M.decoder = nil

--- Parse JSON text.
---@param text string
---@return boolean ok
---@return any value  the decoded value, or the error message
function M.decode(text)
  local fn = M.decoder
  if not fn then
    local v = host_vim()
    fn = v and v.json and v.json.decode
  end
  if type(fn) ~= "function" then
    return false, "lib.lua.logview.json: no JSON decoder"
  end
  return pcall(fn, text)
end

--- Whether `v` is a JSON null as a decoder hands it out (`vim.NIL`,
--- `lib.lua.null.NULL`). A missing value (`nil`) is not one.
---@param v any
---@return boolean
function M.is_null(v)
  if v == nil then
    return false
  end
  if null.is_null(v) then
    return true
  end
  local h = host_vim()
  return h ~= nil and h.NIL ~= nil and v == h.NIL
end

--- The null value to store where JSON has a `null` (a table cannot hold `nil`):
--- the host's `vim.NIL` when it has one, so a value built here looks like one
--- `decode` returned, else `lib.lua.null.NULL`.
---@return any
function M.null()
  local h = host_vim()
  if h ~= nil and h.NIL ~= nil then
    return h.NIL
  end
  return null.NULL
end

--- The lines of `s`, split at every `\n` (an empty string is one empty line).
---@param s string
---@return string[]
function M.lines(s)
  local out = {}
  local pos = 1
  while true do
    local nl = s:find("\n", pos, true)
    if not nl then
      out[#out + 1] = s:sub(pos)
      return out
    end
    out[#out + 1] = s:sub(pos, nl - 1)
    pos = nl + 1
  end
end

--- Whether `t` is a list: a table whose keys are exactly 1..n (an empty table is one).
---@param t any
---@return boolean
function M.is_list(t)
  if type(t) ~= "table" then
    return false
  end
  local n = 0
  for _ in pairs(t) do
    n = n + 1
    if t[n] == nil then
      return false
    end
  end
  return true
end

--- Whether `t` is an empty table marked as an object (`vim.empty_dict()`).
---@param t table
---@return boolean
local function is_empty_dict(t)
  local h = host_vim()
  local mt = h and rawget(h, "_empty_dict_mt")
  return mt ~= nil and getmetatable(t) == mt
end

--- JSON text of `v`, object keys sorted. Raises on a value JSON cannot hold (a
--- function, a key that is neither a string nor a number, NaN).
---@param v any
---@return string
function M.encode(v)
  -- `lib.lua.null.NULL` is an empty table: a null before any table rule.
  if M.is_null(v) then
    return "null"
  end
  if type(v) == "table" and next(v) == nil then
    return is_empty_dict(v) and "{}" or "[]"
  end
  -- Tables element by element: lib.lua.json.encode writes every empty table as
  -- `[]`, an empty dict below the top would lose its `{}`.
  if type(v) == "table" then
    return M.encode_table(v)
  end
  -- Numbers as Neovim writes them ("%.16g": 1/3 is 0.3333333333333333, 3.0 is
  -- 3), so a filled template reads the same here and in Neovim's own encoder;
  -- lib.lua.json.encode rounds to 14 digits.
  if type(v) == "number" then
    if v ~= v or v == math.huge or v == -math.huge then
      error("lib.lua.logview.json.encode: cannot encode NaN or Infinity", 0)
    end
    return string.format("%.16g", v)
  end
  local text, err = encode_mod(M.is_null(v) and null.NULL or v)
  if not text then
    error("lib.lua.logview.json.encode: " .. tostring(err), 0)
  end
  return text
end

--- `encode` of a non-empty table: a list or an object, element by element, so
--- an empty dict at any depth keeps `{}`.
---@param v table
---@return string
function M.encode_table(v)
  local parts = {}
  if M.is_list(v) then
    for i = 1, #v do
      parts[i] = M.encode(v[i])
    end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  local keys = {}
  for k in pairs(v) do
    local kt = type(k)
    if kt ~= "string" and kt ~= "number" then
      error(("Cannot serialise %s: table key must be a number or string"):format(kt), 0)
    end
    keys[#keys + 1] = k
  end
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)
  for i, k in ipairs(keys) do
    parts[i] = M.encode(tostring(k)) .. ":" .. M.encode(v[k])
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

return M
