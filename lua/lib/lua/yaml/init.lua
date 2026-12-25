---@module 'lib.lua.yaml'
--- Deliberately minimal, dependency-free YAML-ish decoder, pure Lua.
---
--- This is NOT a spec-complete YAML parser. Unsupported on purpose:
---   * anchors/aliases (`&foo`, `*foo`), also in flow collections and after a
---     tag -- refused
---   * block scalars (`|`, `>`) -- refused
---   * nested sequences on one line (`- - a`) -- refused
---   * multi-document streams (`---` / `...` at column 0) -- refused
---   * flow style (`{a: 1}`, `[1, 2, 3]`) and tags (`!!str`) -- the value is
---     the source text as a string; the encoder writes that text back
---   * multi-key inline list records: `- a: 1` is supported as a single-key
---     shorthand producing `{ a = 1 }`; additional fields for the same
---     record must instead use a bare `-` line followed by a
---     more-indented `key: value` block
---
--- Indentation must use spaces (a tab in it is refused). Each nesting level's
--- lines must share exactly one indent width; any line indented *more* than its
--- block's width starts a nested block, any line indented *less* closes the
--- current block. An indent that doesn't match any open level (e.g. a
--- dedent to a width that was never opened) is reported as an error. A list
--- under a key may sit at the same indent as the key.
---
--- `key: value` needs a blank (or the end of the line) after the colon, so
--- `http://host` and `12:30` are scalars. A repeated key is an error.
---
--- YAML `null`/`~`/empty values decode to `lib.lua.null.NULL`, so a key
--- without a value stays a key.
---
--- What a Lua value cannot carry is kept on the returned tables' metatables
--- for the encoder: the source spelling of a key or scalar it would write
--- differently (`1.10`, `0x1A`, `'quoted'`, `~`), and, on the root, the fact
--- that the text had comments. The root also says that it was decoded, so the
--- encoder leaves flow collections and tags bare. Comments themselves are not kept, so the
--- encoder refuses such a document unless told `drop_comments = true`. A table
--- built by copying values into new tables loses both.

local strings = require("lib.lua.strings.core")
local null = require("lib.lua.null")
local encode = require("lib.lua.yaml.encode")

local NULL = null.NULL

local M = {}

---@internal
---@param s string
---@return string
local function trim(s)
  return strings.trim(s)
end

---@internal
---@param s string
---@return integer
local function leading_spaces(s)
  local sp = s:match("^( *)")
  return #sp
end

---@internal
---@param cp integer
---@return string
local function utf8_char(cp)
  if cp < 0x80 then
    return string.char(cp)
  end
  local function cont(shift)
    return 0x80 + math.floor(cp / 2 ^ shift) % 64
  end
  if cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 64), cont(0))
  end
  if cp < 0x10000 then
    return string.char(0xE0 + math.floor(cp / 4096), cont(6), cont(0))
  end
  return string.char(0xF0 + math.floor(cp / 262144), cont(12), cont(6), cont(0))
end

local ESCAPES = {
  ["0"] = "\0",
  a = "\a",
  b = "\b",
  t = "\t",
  ["\t"] = "\t",
  n = "\n",
  v = "\v",
  f = "\f",
  r = "\r",
  e = "\27",
  [" "] = " ",
  ['"'] = '"',
  ["/"] = "/",
  ["\\"] = "\\",
  N = utf8_char(0x85),
  _ = utf8_char(0xA0),
  L = utf8_char(0x2028),
  P = utf8_char(0x2029),
}

local HEX_LENGTH = { x = 2, u = 4, U = 8 }

---Decode the quoted scalar that starts at `s:sub(1, 1)`.
---@internal
---@param s string
---@return string|nil value
---@return integer|string last Index of the closing quote, or an error message
local function read_quoted(s)
  local quote = s:sub(1, 1)
  local parts = {}
  local i = 2
  while i <= #s do
    local c = s:sub(i, i)
    if c == quote then
      if quote == "'" and s:sub(i + 1, i + 1) == "'" then
        parts[#parts + 1] = "'"
        i = i + 2
      else
        return table.concat(parts), i
      end
    elseif c == "\\" and quote == '"' then
      local e = s:sub(i + 1, i + 1)
      local len = HEX_LENGTH[e]
      if len then
        local hex = s:sub(i + 2, i + 1 + len)
        local cp = #hex == len and not hex:find("%X") and tonumber(hex, 16)
        if not cp or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
          return nil, "unsupported escape"
        end
        parts[#parts + 1] = utf8_char(cp)
        i = i + 2 + len
      elseif ESCAPES[e] then
        parts[#parts + 1] = ESCAPES[e]
        i = i + 2
      else
        return nil, "unsupported escape"
      end
    else
      parts[#parts + 1] = c
      i = i + 1
    end
  end
  return nil, "unterminated quoted scalar"
end

---Cut the comment off a flow collection; a `#` inside one of its quoted
---strings is not a comment. Also tells whether a node in the collection starts
---with `&` or `*`: written back with sorted keys, an alias could end up in
---front of its anchor.
---@internal
---@param s string
---@return string value
---@return boolean had_comment
---@return boolean has_anchor
local function cut_flow_comment(s)
  local quote = nil
  -- the last character outside quotes that was not a blank
  local last, spaced = "", false
  -- whether `last` is a ':' right behind a quoted key (`{"k":*x}`)
  local json_colon = false
  local i = 1
  while i <= #s do
    local c = s:sub(i, i)
    local before = s:sub(i - 1, i - 1)
    if quote then
      -- `\"` and `''` are a quote character inside the string, not its end.
      if (quote == '"' and c == "\\") or (quote == "'" and s:sub(i, i + 1) == "''") then
        i = i + 1
      elseif c == quote then
        quote = nil
        last, spaced = c, false
      end
    elseif (c == '"' or c == "'") and before:find("^[%[{,:%s]") then
      quote = c
    elseif c == "#" and before:find("^%s") then
      return trim(s:sub(1, i - 1)), true, false
    elseif c:find("^%s") then
      spaced = true
    else
      if c == "&" or c == "*" then
        local after_colon = last == ":" and (spaced or json_colon)
        if last == "[" or last == "{" or last == "," or after_colon then
          return s, false, true
        end
      end
      json_colon = c == ":" and (last == '"' or last == "'")
      last, spaced = c, false
    end
    i = i + 1
  end
  return s, false, false
end

---Parse the text after `key:` or `- ` (or a whole list item).
---@internal
---@param s string Trimmed
---@return any value `NULL` for an empty/null value, nil on error
---@return string text The source spelling, without comment
---@return boolean had_comment
---@return string|nil err
local function parse_scalar(s)
  local first = s:sub(1, 1)
  if first == "#" then
    return NULL, "", true, nil
  end

  if first == '"' or first == "'" then
    local value, last = read_quoted(s)
    if value == nil then
      return nil, s, false, tostring(last)
    end
    local after = trim(s:sub(last + 1))
    if after ~= "" and after:sub(1, 1) ~= "#" then
      return nil, s, false, "unexpected text after a quoted scalar"
    end
    return value, s:sub(1, last), after ~= "", nil
  end

  -- A tag stays part of the text, but what follows it is read by its own
  -- rules: a `#` in a quoted string there is not a comment.
  local tag, node = s:match("^(!%S*%s+)(.*)$")
  tag, node = tag or "", node or s
  local head = node:sub(1, 1)

  local text, had_comment = s, false
  if tag ~= "" and (head == '"' or head == "'") then
    local value, last = read_quoted(node)
    if value == nil then
      return nil, s, false, tostring(last)
    end
    local after = trim(node:sub(last + 1))
    if after ~= "" and after:sub(1, 1) ~= "#" then
      return nil, s, false, "unexpected text after a quoted scalar"
    end
    text, had_comment = tag .. node:sub(1, last), after ~= ""
  elseif head == "[" or head == "{" then
    local flow, cut, anchored = cut_flow_comment(node)
    if anchored then
      return nil, s, false, "anchors and aliases are not supported"
    end
    text, had_comment = tag .. flow, cut
  else
    local at = s:find("%s#")
    if at then
      text, had_comment = trim(s:sub(1, at - 1)), true
    end
  end

  if text:find("^[&*]") or (tag ~= "" and head:find("^[&*]")) then
    return nil, text, had_comment, "anchors and aliases are not supported"
  end
  if text:find("^[|>][-+%d]*$") then
    return nil, text, had_comment, "block scalars are not supported"
  end

  if text == "" or text == "null" or text == "~" then
    return NULL, text, had_comment, nil
  end
  if text == "true" then
    return true, text, had_comment, nil
  end
  if text == "false" then
    return false, text, had_comment, nil
  end
  -- The leading digit keeps `nan` and `inf` strings.
  if text:find("^[-+]?%.?%d") then
    local num = tonumber(text)
    if num ~= nil then
      return num, text, had_comment, nil
    end
  end
  return text, text, had_comment, nil
end

---Split `key: rest`. Returns nothing when `content` is not a mapping entry.
---@internal
---@param content string Trimmed
---@return string|nil key_text Source spelling of the key
---@return string|nil key
---@return string|nil rest Trimmed
---@return string|nil err
local function split_key(content)
  local first = content:sub(1, 1)
  if first == "[" or first == "{" or first == "#" then
    return nil
  end

  if first == '"' or first == "'" then
    local key, last = read_quoted(content)
    if key == nil then
      return nil, nil, nil, tostring(last)
    end
    local rest = content:sub(last + 1):match("^%s*:(.*)$")
    if not rest or not (rest == "" or rest:find("^%s")) then
      return nil
    end
    return content:sub(1, last), key, trim(rest)
  end

  local from = 1
  while true do
    local at = content:find(":", from, true)
    if not at then
      return nil
    end
    local after = content:sub(at + 1, at + 1)
    if after == "" or after:find("^%s") then
      local key = trim(content:sub(1, at - 1))
      if key == "" or key:find("%s#") then
        return nil
      end
      if key:find("^[&*]") then
        return nil, nil, nil, "anchors and aliases are not supported"
      end
      return key, key, trim(content:sub(at + 1))
    end
    from = at + 1
  end
end

---True when `content` is a list-item line (`-` alone, or `- ...`).
---@internal
---@param content string
---@return boolean
local function is_list_item(content)
  return content == "-" or content:sub(1, 2) == "- "
end

---@class YamlLine
---@field indent integer
---@field content string
---@field lineno integer

---@internal
---@param text string
---@return YamlLine[]|nil lines
---@return integer|string|nil comment_line First comment line; error message when `lines` is nil
local function tokenize(text)
  ---@type YamlLine[]
  local lines = {}
  local lineno, comment_line = 0, nil
  for raw_line in (text .. "\n"):gmatch("(.-)\n") do
    lineno = lineno + 1
    local line = raw_line:gsub("\r$", "")
    local content = trim(line)
    -- `---` and `...` at column 0 split or end a document; `--- a: 1` would
    -- otherwise become the key `--- a`.
    local marker = line:sub(1, 3)
    if (marker == "---" or marker == "...") and (#line == 3 or line:find("^%s", 4)) then
      return nil,
        "multiple documents and document markers ('"
          .. marker
          .. "') are not supported at line "
          .. lineno
    end
    if content:sub(1, 1) == "#" then
      comment_line = comment_line or lineno
    elseif content ~= "" then
      if line:find("^ *\t") then
        return nil, "tab in the indentation at line " .. lineno
      end
      lines[#lines + 1] = { indent = leading_spaces(line), content = content, lineno = lineno }
    end
  end
  return lines, comment_line
end

---Remember on `tbl` what a plain Lua table cannot say about its source.
---@internal
---@param tbl table
---@param field "__yaml_raw"|"__yaml_keys"|"__yaml_comments"|"__yaml_comment_line"|"__yaml_decoded"
---@param key any
---@param value any
local function remember(tbl, field, key, value)
  local meta = getmetatable(tbl)
  if not meta then
    meta = {}
    setmetatable(tbl, meta)
  end
  if field == "__yaml_comments" or field == "__yaml_decoded" then
    meta[field] = true
    return
  end
  if field == "__yaml_comment_line" then
    meta[field] = key
    return
  end
  meta[field] = meta[field] or {}
  meta[field][key] = value
end

---Store a parsed scalar, noting its spelling when the encoder would differ.
---@internal
---@param tbl table
---@param key any
---@param value any
---@param text string
local function store(tbl, key, value, text)
  tbl[key] = value
  if encode._scalar(value) ~= text then
    remember(tbl, "__yaml_raw", key, { value = value, text = text })
  end
end

---@internal
---@param tbl table
---@param key string
---@param key_text string
local function store_key(tbl, key, key_text)
  if encode._key(key) ~= key_text then
    remember(tbl, "__yaml_keys", key, key_text)
  end
end

---Decode a minimal-YAML-subset string into a nested Lua table.
---@nodiscard
---@param text string
---@return table|nil data
---@return string|nil err
function M.simple_parse(text)
  if type(text) ~= "string" then
    return nil, "invalid input: expected string"
  end

  local lines, first_comment = tokenize(text)
  if not lines then
    return nil, tostring(first_comment)
  end
  local comment_line = first_comment --[[@as integer|nil]]

  ---@internal
  ---@param had_comment boolean
  ---@param lineno integer
  local function note_comment(had_comment, lineno)
    if had_comment and (not comment_line or lineno < comment_line) then
      comment_line = lineno
    end
  end

  local pos = 1
  local parse_block

  ---The block that belongs to a key or list item without an inline value:
  ---the deeper-indented lines, or (under a key) a list at the same indent.
  ---@internal
  ---@param indent integer
  ---@param under_key boolean
  ---@return table|nil child
  ---@return string|nil err
  local function parse_child(indent, under_key)
    local line = lines[pos]
    if line and line.indent > indent then
      return parse_block(indent + 1, false)
    end
    if under_key and line and line.indent == indent and is_list_item(line.content) then
      return parse_block(indent, true)
    end
    return NULL
  end

  ---Parse one block (map or list) whose lines all share the same indent,
  ---which must be >= `min_indent`. Stops when a line dedents below that
  ---shared indent, or when input is exhausted. A `compact` list (same indent
  ---as its key) also stops at the first line that is not a list item.
  ---@internal
  ---@param min_indent integer
  ---@param compact boolean
  ---@return table|nil block
  ---@return string|nil err
  parse_block = function(min_indent, compact)
    if pos > #lines or lines[pos].indent < min_indent then
      return {}, nil
    end

    local indent = lines[pos].indent
    local list_mode = is_list_item(lines[pos].content)
    local block = {}

    while pos <= #lines do
      local line = lines[pos]
      if line.indent < indent or (compact and not is_list_item(line.content)) then
        break
      end
      local function fail(message)
        return nil, message .. " at line " .. line.lineno
      end
      if line.indent > indent then
        return fail("bad indentation")
      end

      if list_mode then
        if not is_list_item(line.content) then
          return fail("expected list item ('- ...')")
        end
        local rest = line.content == "-" and "" or trim(line.content:sub(3))
        pos = pos + 1
        local index = #block + 1

        if rest == "" then
          local child, err = parse_child(indent, false)
          if err then
            return nil, err
          end
          if child == NULL then
            store(block, index, NULL, "")
          else
            block[index] = child
          end
        elseif is_list_item(rest) then
          return fail("nested sequences on one line are not supported")
        else
          local key_text, key, val, key_err = split_key(rest)
          if key_err then
            return fail(key_err)
          end
          if key then
            local v, source, had_comment, err = parse_scalar(val)
            if err then
              return fail(err)
            end
            note_comment(had_comment, line.lineno)
            local entry = {}
            store_key(entry, key, key_text)
            store(entry, key, v, source)
            block[index] = entry
          else
            local v, source, had_comment, err = parse_scalar(rest)
            if err then
              return fail(err)
            end
            note_comment(had_comment, line.lineno)
            -- `-<tab># x`: the item is a list marker once the comment is gone,
            -- and writing it back (`- -`) would not decode.
            if source == "-" then
              return fail("nested sequences on one line are not supported")
            end
            store(block, index, v, source)
          end
        end
      else
        -- `- a: 1` here would otherwise become the key `- a`.
        if is_list_item(line.content) then
          return fail("list item among mapping keys")
        end
        local key_text, key, rest, key_err = split_key(line.content)
        if key_err then
          return fail(key_err)
        end
        if not key then
          return nil, "malformed line " .. line.lineno .. ": expected 'key: value'"
        end
        if block[key] ~= nil then
          return fail("duplicate key '" .. key .. "'")
        end
        pos = pos + 1
        store_key(block, key, key_text)

        local v, source, had_comment, err = parse_scalar(rest)
        if err then
          return fail(err)
        end
        note_comment(had_comment, line.lineno)
        if source == "" then
          local child, child_err = parse_child(indent, true)
          if child_err then
            return nil, child_err
          end
          if child == NULL then
            store(block, key, NULL, "")
          else
            block[key] = child
          end
        else
          store(block, key, v, source)
        end
      end
    end

    return block, nil
  end

  local result, err = parse_block(0, false)
  if err then
    return nil, err
  end
  if pos <= #lines then
    return nil, "bad indentation at line " .. lines[pos].lineno
  end
  remember(result, "__yaml_decoded")
  if comment_line then
    -- `__yaml_comments` stays a plain `true`: consumers compare it.
    remember(result, "__yaml_comments")
    remember(result, "__yaml_comment_line", comment_line)
  end
  return result, nil
end

-- Callable module: `yaml.encode(value)` and `yaml.encode.pretty(value)`.
---@type Lib.Yaml.Encode
M.encode = encode

---@type LibYaml
return M
