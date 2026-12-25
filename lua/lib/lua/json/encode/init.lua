---@module 'lib.lua.json.encode'
--- Pure-Lua JSON encoder — the counterpart to `lib.lua.json.decode`.
---
--- Editor-independent by design (no `vim` API call), so it works in plain Lua,
--- LuaJIT and Neovim alike. Where `vim.json.encode` is available it is NOT
--- used on purpose: this module guarantees identical behavior on every
--- platform and runtime.
---
---   local encode = require("lib.lua.json.encode")
---   encode({ a = 1, list = { 1, 2, 3 } })   -- '{"a":1,"list":[1,2,3]}'
---   encode.pretty({ a = 1 })                -- multi-line, 2-space indent
---
--- Semantics:
---   * strings        -> escaped per RFC 8259 (control chars as \u00XX)
---   * numbers        -> integers without trailing ".0", other values in the
---                       shortest spelling that reads back the same; NaN,
---                       Inf and integers in 2^53..2^64 (exclusive of 2^53,
---                       where digits are already lost) are an error
---   * booleans, nil  -> true/false/null (nil only representable as a value
---                       inside nothing — top-level nil encodes to "null")
---   * lib.lua.null.NULL -> "null" (the shared sentinel for an explicit null
---                       *inside* a table, where real Lua nil cannot live)
---   * tables         -> contiguous 1..n integer keys => JSON array,
---                       otherwise JSON object; keys are stringified
---                       (string/number keys only) and sorted by default for
---                       deterministic output. Empty tables encode as "[]"
---                       (mirrors decode.is_array_like, which treats {} as
---                       array-like), except one the host marks as an object
---                       (Neovim: `vim.empty_dict()`, which is what
---                       `vim.json.decode` returns for `{}`), which is "{}".
---                       A list with a hole and two keys with one text
---                       (`[1]`, `["1"]`) are an error.
---   * cycles, functions, userdata, threads -> nil + error message
---
--- Errors are reported as `nil, err` — the encoder never throws.

local null = require("lib.lua.null")

local M = {}

-- =========================================================
-- String escaping
-- =========================================================

local NAMED_ESCAPES = {
  ['"'] = '\\"',
  ["\\"] = "\\\\",
  ["\b"] = "\\b",
  ["\f"] = "\\f",
  ["\n"] = "\\n",
  ["\r"] = "\\r",
  ["\t"] = "\\t",
}

---@internal
---@param c string # single char
---@return string
local function escape_char(c)
  return NAMED_ESCAPES[c] or string.format("\\u%04x", c:byte())
end

---@internal
---@param s string
---@return string
local function encode_string(s)
  return '"' .. s:gsub('[%z\1-\31\\"]', escape_char) .. '"'
end

-- =========================================================
-- Number formatting
-- =========================================================

---@internal
---@param n number
---@return string|nil encoded
---@return string|nil err
local function encode_number(n)
  if n ~= n then
    return nil, "cannot encode NaN"
  end
  if n == math.huge or n == -math.huge then
    return nil, "cannot encode Infinity"
  end
  -- Integral values without a fractional marker ("1", not "1.0").
  -- math.type exists on Lua 5.3+; the modulo check covers 5.1/LuaJIT.
  ---@diagnostic disable-next-line: deprecated
  if math.type and math.type(n) == "integer" then
    return tostring(n), nil
  end
  local size = math.abs(n)
  if n % 1 == 0 and size <= 2 ^ 53 then
    return string.format("%.0f", n), nil
  end
  -- A double does not hold every integer up here: an ID read from text has
  -- most likely lost digits already. Past the 64-bit range it is a float.
  if size > 2 ^ 53 and size <= 2 ^ 64 then
    return nil, ("cannot encode %.17g: integers beyond 2^53 are not exact"):format(n)
  end
  -- The shortest spelling that reads back as the same double.
  local text
  for digits = 15, 17 do
    text = string.format("%." .. digits .. "g", n)
    if tonumber(text) == n then
      break
    end
  end
  return text, nil
end

---@internal
---The text of a map key. A number is spelled like a number value, so that two
---keys do not become one by rounding (`tostring` keeps 14 digits).
---@param k string|number
---@return string|nil name
---@return string|nil err
local function key_name(k)
  if type(k) == "number" and k ~= math.huge and k ~= -math.huge then
    return encode_number(k)
  end
  return tostring(k), nil
end

-- =========================================================
-- Table shape helpers
-- =========================================================

--- Contiguous positive integer keys starting at 1 (Lua array semantics).
--- Same definition as `lib.lua.json.decode.to_string_array.is_array_like`,
--- duplicated locally to keep the encoder dependency-free.
---@internal
---@param t table
---@return boolean
local function is_array_like(t)
  local i = 0
  for _ in pairs(t) do
    i = i + 1
    if t[i] == nil then
      return false
    end
  end
  return true
end

--- Whether the host marked `t` as an object: the metatable of Neovim's
--- `vim.empty_dict()`. Reads the global through `rawget`, so outside Neovim
--- there is no marker and nothing changes. Only asked for an empty table.
---@internal
---@param t table
---@return boolean
local function is_empty_dict(t)
  local mt = getmetatable(t)
  if mt == nil then
    return false
  end
  local host = rawget(_G, "vim")
  return type(host) == "table" and mt == rawget(host, "_empty_dict_mt")
end

--- Where `path` points, for an error: `a.b[2]`.
---@internal
---@param path (string|number)[]
---@return string
local function place(path)
  local text = ""
  for _, step in ipairs(path) do
    if type(step) == "number" then
      text = text .. "[" .. step .. "]"
    else
      text = text .. (text == "" and "" or ".") .. step
    end
  end
  return text == "" and "the top level" or text
end

--- A list with a gap: only whole numbers from 1 on as keys, which start at 1 or
--- fill at least half of the slots. A table with few, far-apart numbers (status
--- codes, years) is a map. The rule of `lib.lua.yaml.encode`.
---@internal
---@param t table
---@param keys (string|number)[] # all keys of `t`
---@return integer|nil hole # the first missing index
local function hole_in(t, keys)
  local highest = 0
  for _, k in ipairs(keys) do
    if type(k) ~= "number" or k < 1 or k % 1 ~= 0 or k == math.huge then
      return nil
    end
    highest = math.max(highest, k)
  end
  if highest == #keys or not (t[1] ~= nil or highest <= 2 * #keys) then
    return nil
  end
  local i = 1
  while t[i] ~= nil do
    i = i + 1
  end
  return i
end

-- =========================================================
-- Core encoder
-- =========================================================

---@internal
---@param value any
---@param opts Lib.JSON.EncodeOpts
---@param indent string|nil # resolved indent unit, nil = compact
---@param level integer
---@param seen table # identity set for cycle detection
---@param path (string|number)[] # keys and indices down to `value`, for errors
---@return string|nil encoded
---@return string|nil err
local function encode_value(value, opts, indent, level, seen, path)
  if null.is_null(value) then
    return "null", nil
  end

  local t = type(value)

  if t == "nil" then
    -- Unreachable through a table traversal (a table key mapped to real Lua
    -- `nil` isn't a key at all -- see `lib.lua.null`), kept for a direct
    -- top-level `M.encode(nil)` call.
    return "null", nil
  elseif t == "boolean" then
    return value and "true" or "false", nil
  elseif t == "number" then
    return encode_number(value)
  elseif t == "string" then
    return encode_string(value), nil
  elseif t ~= "table" then
    return nil, "cannot encode value of type '" .. t .. "'"
  end

  if seen[value] then
    return nil, "cannot encode cyclic table"
  end
  seen[value] = true

  local open_pad, item_pad, close_pad = "", "", ""
  if indent then
    open_pad = "\n" .. indent:rep(level + 1)
    item_pad = open_pad
    close_pad = "\n" .. indent:rep(level)
  end

  local out
  if is_array_like(value) then
    local parts = {}
    for i = 1, #value do
      path[#path + 1] = i
      local enc, err = encode_value(value[i], opts, indent, level + 1, seen, path)
      if not enc then
        return nil, err
      end
      path[#path] = nil
      parts[i] = enc
    end
    if #parts == 0 then
      out = is_empty_dict(value) and "{}" or "[]"
    else
      out = "[" .. open_pad .. table.concat(parts, "," .. item_pad) .. close_pad .. "]"
    end
  else
    -- Object: string/number keys only; sorted for deterministic output
    -- (mirrors the stable key ordering of decode.table_to_string_array).
    local keys = {}
    for k in pairs(value) do
      local kt = type(k)
      if kt ~= "string" and kt ~= "number" then
        return nil, "cannot encode table key of type '" .. kt .. "'"
      end
      keys[#keys + 1] = k
    end
    -- A marked object (`vim.empty_dict()`) that was filled is a map on purpose.
    local hole = not is_empty_dict(value) and hole_in(value, keys)
    if hole then
      return nil,
        ('cannot encode the list at %s: item %d is missing (a hole); if this is a map with number keys, give the keys as text (["1"])'):format(
          place(path),
          hole
        )
    end
    if opts.sort_keys ~= false then
      table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
      end)
    end

    local colon = indent and ": " or ":"
    local parts, names = {}, {}
    for i, k in ipairs(keys) do
      path[#path + 1] = type(k) == "number" and k or tostring(k)
      local enc, err = encode_value(value[k], opts, indent, level + 1, seen, path)
      if not enc then
        return nil, err
      end
      path[#path] = nil
      local name, key_err = key_name(k)
      if not name then
        return nil, key_err
      end
      -- `[1]` and `["1"]` are one key in the text: a reader would drop a value
      if names[name] then
        return nil,
          ('cannot encode the table at %s: two keys are written as "%s"'):format(place(path), name)
      end
      names[name] = true
      parts[i] = encode_string(name) .. colon .. enc
    end
    out = "{" .. open_pad .. table.concat(parts, "," .. item_pad) .. close_pad .. "}"
  end

  seen[value] = nil
  return out, nil
end

-- =========================================================
-- Public API
-- =========================================================

--- Encode a Lua value as a JSON string.
---@param value any
---@param opts? Lib.JSON.EncodeOpts
---@return string|nil encoded # JSON string, or nil on failure
---@return string|nil err     # error message when encoding failed
function M.encode(value, opts)
  opts = opts or {}

  local indent = opts.indent
  if type(indent) == "number" then
    indent = indent > 0 and string.rep(" ", indent) or nil
  elseif type(indent) ~= "string" or indent == "" then
    indent = nil
  end

  return encode_value(value, opts, indent, 0, {}, {})
end

--- Convenience wrapper: multi-line output with 2-space indentation.
---@param value any
---@param opts? Lib.JSON.EncodeOpts # `indent` defaults to 2 here
---@return string|nil encoded
---@return string|nil err
function M.pretty(value, opts)
  opts = opts or {}
  if opts.indent == nil then
    opts = { indent = 2, sort_keys = opts.sort_keys }
  end
  return M.encode(value, opts)
end

-- The module itself is callable: `json.encode(value)` and
-- `json.encode.pretty(value)` both work.
setmetatable(M, {
  __call = function(_, value, opts)
    return M.encode(value, opts)
  end,
})

---@type Lib.JSON.Encode
return M
