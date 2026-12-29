---@module 'lib.lua.xml.encode'
--- Pure-Lua XML encoder — the counterpart to `lib.lua.xml.decode`, same
--- element-tree shape: `{ tag = "name", attrs = {...}, children = {...} }`.
---
---   local xml = require("lib.lua.xml")
---   xml.encode({ tag = "a", attrs = { id = "1" }, children = { "hi" } })
---   -- '<a id="1">hi</a>'
---   xml.encode.pretty(value)          -- multi-line, 2-space indent
---   xml.encode(value, { indent = 4 }) -- multi-line, 4-space indent
---
--- Unlike `lib.lua.yaml.encode` (whose block-style subset has no single-line
--- form), XML has no such restriction: `encode` with no `indent` produces one
--- compact line, exactly mirroring `lib.lua.json.encode`'s own
--- compact-by-default / `.pretty` convenience-wrapper API.
---
--- Semantics:
---   * a table with a string `tag` field is an element; `attrs` (table,
---     optional) and `children` (array of elements/strings, optional)
---   * a childless element (no `children`, or an empty array) self-closes:
---     `<tag/>`
---   * a single plain-string child stays inline: `<tag>text</tag>`
---   * `&`, `<`, `>` (and `"` inside attribute values) are escaped (no CDATA
---     emission -- plain escaping covers every text/attribute case this
---     encoder produces)
---   * a tab or line break in an attribute value, a line break in the only text
---     of an element when that is nothing but whitespace, and every character
---     of a whitespace-only text beside other children is written as a character
---     reference: typed, it would read back as a space, or as indentation. An
---     element with such a text beside other children is written without
---     indentation, which would otherwise become part of that text
---   * an element with visible text beside its elements (`<p>a <b>b</b></p>`),
---     or with `xml:space="preserve"`, is written as it is, with no indentation
---     and its blanks typed, and so are the elements in it until an
---     `xml:space="default"`: there every blank is content
---   * cycles, or a child that is neither a string nor an element table ->
---     nil + error message
---
--- Errors are reported as `nil, err` — the encoder never throws.

local M = {}

local TEXT_ESCAPES = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" }
local ATTR_ESCAPES = {
  ["&"] = "&amp;",
  ["<"] = "&lt;",
  [">"] = "&gt;",
  ['"'] = "&quot;",
  ["\t"] = "&#9;",
  ["\n"] = "&#10;",
  ["\r"] = "&#13;",
}
local BREAK_ESCAPES = { ["\n"] = "&#10;", ["\r"] = "&#13;" }
-- A text of nothing but whitespace beside other children: typed, any of the four would be dropped as indentation.
local BLANK_ESCAPES = { [" "] = "&#32;", ["\t"] = "&#9;", ["\n"] = "&#10;", ["\r"] = "&#13;" }

-- Matches `lib.lua.tables.path_flatten`'s own `max_depth` default -- without
-- this, a pathologically deep (but well-formed) element tree would overflow
-- the Lua call stack in `emit_element`'s recursion instead of failing
-- cleanly with `nil, err`.
local MAX_DEPTH = 64

---@internal
---@param s string
---@return string
local function escape_text(s)
  return (s:gsub("[&<>]", TEXT_ESCAPES))
end

---@internal
---@param s string
---@return string
local function escape_attr(s)
  return (s:gsub('[&<>"\t\n\r]', ATTR_ESCAPES))
end

---@internal
--- The only text of an element. Without a visible character its line breaks would read back as the
--- indentation of an empty element, unless the element keeps its whitespace.
---@param s string
---@param keep boolean
---@return string
local function escape_leaf(s, keep)
  if keep or s:find("%S") then
    return escape_text(s)
  end
  return (s:gsub("[\n\r]", BREAK_ESCAPES))
end

---@internal
--- Render `attrs` as `' name="value"'*`, sorted for deterministic output.
---@param attrs table<string, any>|nil
---@return string
local function encode_attrs(attrs)
  if type(attrs) ~= "table" then
    return ""
  end
  local names = {}
  for k in pairs(attrs) do
    names[#names + 1] = k
  end
  table.sort(names)

  local parts = {}
  for _, k in ipairs(names) do
    parts[#parts + 1] = (' %s="%s"'):format(k, escape_attr(tostring(attrs[k])))
  end
  return table.concat(parts)
end

---@internal
--- Whether `el` has visible text beside elements.
---@param children table
---@return boolean
local function is_mixed(children)
  local text, element = false, false
  for i = 1, #children do
    local child = children[i]
    if type(child) == "table" then
      element = true
    elseif type(child) == "string" and child:find("%S") then
      text = true
    end
  end
  return text and element
end

---@internal
---@param el any
---@param indent integer|nil # nil = compact (no newlines/padding)
---@param level integer
---@param seen table
---@param keep boolean # an element around `el` keeps its whitespace
---@return string|nil encoded
---@return string|nil err
local function emit_element(el, indent, level, seen, keep)
  if level > MAX_DEPTH then
    return nil, ("maximum element nesting depth (%d) exceeded"):format(MAX_DEPTH)
  end
  if type(el) ~= "table" or type(el.tag) ~= "string" then
    return nil, "expected an element table with a string 'tag' field"
  end
  if seen[el] then
    return nil, "cannot encode cyclic element tree"
  end
  seen[el] = true

  local open = "<" .. el.tag .. encode_attrs(el.attrs)
  local children = el.children

  if type(children) ~= "table" or #children == 0 then
    seen[el] = nil
    return open .. "/>", nil
  end

  local space = type(el.attrs) == "table" and el.attrs["xml:space"]
  if space == "preserve" then
    keep = true
  elseif space == "default" then
    keep = false
  end
  keep = keep or is_mixed(children)

  if #children == 1 and type(children[1]) == "string" then
    seen[el] = nil
    return open .. ">" .. escape_leaf(children[1], keep) .. "</" .. el.tag .. ">", nil
  end

  -- A whitespace-only text is content (a decoded tree has no indentation in it). Where whitespace is
  -- kept it can be typed.
  local parts = {}
  local references = false
  for i = 1, #children do
    local child = children[i]
    if type(child) == "string" then
      if keep or child:find("%S") then
        parts[#parts + 1] = escape_text(child)
      elseif child ~= "" then
        parts[#parts + 1] = (child:gsub("[ \t\n\r]", BLANK_ESCAPES))
        references = true
      end
    else
      local enc, err = emit_element(child, indent, level + 1, seen, keep)
      if not enc then
        return nil, err
      end
      parts[#parts + 1] = enc
    end
  end

  -- indentation around a reference would be read back as part of its text
  local pretty = indent and not references and not keep
  local child_pad = pretty and ("\n" .. string.rep(" ", (level + 1) * indent)) or ""
  local close_pad = pretty and ("\n" .. string.rep(" ", level * indent)) or ""

  seen[el] = nil
  return open
    .. ">"
    .. child_pad
    .. table.concat(parts, child_pad)
    .. close_pad
    .. "</"
    .. el.tag
    .. ">",
    nil
end

--- Encode an element tree as XML text.
---@param value any
---@param opts? { indent?: integer } # nil/0 = one compact line (default)
---@return string|nil encoded
---@return string|nil err
function M.encode(value, opts)
  opts = opts or {}
  local indent = opts.indent
  if type(indent) == "number" then
    indent = indent > 0 and indent or nil
  else
    indent = nil
  end

  if type(value) ~= "table" or type(value.tag) ~= "string" then
    return nil, "expected an element table with a string 'tag' field at the top level"
  end

  return emit_element(value, indent, 0, {}, false)
end

--- Convenience wrapper: multi-line output with 2-space indentation.
---@param value any
---@param opts? { indent?: integer } # `indent` defaults to 2 here
---@return string|nil encoded
---@return string|nil err
function M.pretty(value, opts)
  opts = opts or {}
  if opts.indent == nil then
    opts = { indent = 2 }
  end
  return M.encode(value, opts)
end

-- The module itself is callable: `xml.encode(value)` and
-- `xml.encode.pretty(value)` both work, mirroring lib.lua.json.encode.
setmetatable(M, {
  __call = function(_, value, opts)
    return M.encode(value, opts)
  end,
})

---@type Lib.Xml.Encode
return M
