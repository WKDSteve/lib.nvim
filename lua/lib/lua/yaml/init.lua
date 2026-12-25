---@module 'lib.lua.yaml'
--- Deliberately minimal, dependency-free YAML-ish decoder, pure Lua.
---
--- This is NOT a spec-complete YAML parser. Unsupported on purpose:
---   * anchors/aliases (`&foo`, `*foo`), also in flow collections and after a
---     tag -- refused
---   * block scalars (`|`, `>`), also behind a tag -- refused
---   * flow collections over several lines -- refused
---   * a carriage return that no line feed follows -- refused
---   * nested sequences on one line (`- - a`) -- refused
---   * multi-document streams (`---` / `...` at column 0) -- refused, except
---     for one bare `---` in front of the content (see below), as are
---     `--- a: 1` and `%` directives in front of a `---`
---   * flow style (`{a: 1}`, `[1, 2, 3]`) and tags (`!!str`) -- the value is
---     the source text as a string; the encoder writes that text back
--- A list item `- a: 1` is a map, which goes on over the following lines
--- indented to the column of its first key (`  b: 2`); the encoder writes such
--- a map in that form again. Refused: such lines after a tab behind the `-`,
--- or in an item with a `? ` key.
---
--- Indentation must use spaces (a tab in it is refused). Each nesting level's
--- lines must share exactly one indent width; any line indented *more* than its
--- block's width starts a nested block, any line indented *less* closes the
--- current block. An indent that doesn't match any open level (e.g. a
--- dedent to a width that was never opened) is reported as an error. A list
--- under a key may sit at the same indent as the key.
---
--- A document nested deeper than 200 levels of blocks is refused, with the line.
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
--- encoder leaves flow collections and tags bare. A byte order mark in front
--- of the text is not part of the first key; the encoder writes it back first,
--- and likewise one `---` line that stands in front of the content.
--- Spellings of list items belong to their position, so a list also notes what
--- was read there; see `lib.lua.yaml.encode` for a list that changed since.
--- Comments themselves are not kept, so the encoder refuses such a document
--- unless told `drop_comments = true`. A table
--- built by copying values into new tables loses both.

local strings = require("lib.lua.strings.core")
local null = require("lib.lua.null")
local encode = require("lib.lua.yaml.encode")

local NULL = null.NULL
local BOM = "\239\187\191"

-- Levels of nested blocks, the same as the encoder writes. The parser recurses
-- once per level, so without a limit a hostile document ends in a stack overflow.
local MAX_DEPTH = encode._max_depth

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
---strings is not a comment. Also tells whether an alias or anchor starts a node
---in the collection (written back with sorted keys, an alias could end up in
---front of its anchor), and whether the collection closes on this line (the
---continuation lines of one that does not would be read, and sorted, as keys).
---@internal
---@param s string Starts with `[` or `{`
---@return string value
---@return boolean had_comment
---@return boolean has_anchor
---@return boolean closed
local function cut_flow_comment(s)
  local quote = nil
  -- the last character outside quotes that was not a blank or part of a tag
  local last, spaced = "", false
  -- whether `last` is a ':' right behind a quoted key or a collection
  local json_colon = false
  local depth, closed = 0, false
  local i = 1
  while i <= #s do
    local c = s:sub(i, i)
    local before = s:sub(i - 1, i - 1)
    -- whether a node may start here: only there do quotes, tags, anchors and
    -- aliases mean something
    local node_start = last == ""
      or last == "["
      or last == "{"
      or last == ","
      or (last == "?" and spaced)
      or (last == ":" and (spaced or json_colon))
    if quote then
      -- `\"` and `''` are a quote character inside the string, not its end.
      if (quote == '"' and c == "\\") or (quote == "'" and s:sub(i, i + 1) == "''") then
        i = i + 1
      elseif c == quote then
        quote = nil
        last, spaced = c, false
      end
    elseif (c == '"' or c == "'") and node_start then
      quote = c
    elseif c == "#" and before:find("^%s") then
      return trim(s:sub(1, i - 1)), true, false, closed
    elseif c:find("^%s") then
      spaced = true
    elseif c == "!" and node_start then
      -- a tag does not end the node start: `!t &a` is still an anchor
      local stop = s:find("[%s,%[%]{}]", i + 1) or (#s + 1)
      i = stop - 1
      spaced = true
    else
      if (c == "&" or c == "*") and node_start then
        return s, false, true, true
      end
      if not closed and (c == "[" or c == "{") then
        depth = depth + 1
      elseif not closed and (c == "]" or c == "}") then
        depth = depth - 1
        closed = depth == 0
      end
      json_colon = c == ":" and (last == '"' or last == "'" or last == "]" or last == "}")
      -- `?` opens a complex key only where a node starts; elsewhere it is text
      if c ~= "?" or node_start then
        last = c
      else
        last = "a"
      end
      spaced = false
    end
    i = i + 1
  end
  return s, false, false, closed
end

---The part of `content` behind its tags and `? ` indicators, and how long
---that prefix is.
---@internal
---@param content string
---@return string node
---@return integer skipped
local function behind_tags(content)
  local at = 1
  while true do
    local stop = content:match("^!%S*%s+()", at) or content:match("^%?%s+()", at)
    if not stop then
      return content:sub(at), at - 1
    end
    at = stop
  end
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

  -- A tag (or `? `) stays part of the text, but what follows it is read by its
  -- own rules: a `#` in a quoted string there is not a comment.
  local node, skipped = behind_tags(s)
  local tag = s:sub(1, skipped)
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
    local flow, cut, anchored, closed = cut_flow_comment(node)
    if anchored then
      return nil, s, false, "anchors and aliases are not supported"
    end
    if not closed then
      return nil, s, false, "flow collections over several lines are not supported"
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
  -- also behind a tag: its `#` lines are content, not comments
  if text:sub(#tag + 1):find("^[|>][-+%d]*$") then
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

-- The encoder cannot require this module; it gets the question answered here.
encode._reads_back = function(s)
  local value, _, _, err = parse_scalar(s)
  return err == nil and value == s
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

  local node, skipped = behind_tags(content)
  -- an alias or anchor is one also behind a tag or `? `
  if node:find("^[&*]") then
    return nil, nil, nil, "anchors and aliases are not supported"
  end

  local head = node:sub(1, 1)
  if head == '"' or head == "'" then
    local key, last = read_quoted(node)
    if key == nil then
      return nil, nil, nil, tostring(last)
    end
    last = skipped + last
    local rest = content:sub(last + 1):match("^%s*:(.*)$")
    if not rest or not (rest == "" or rest:find("^%s")) then
      return nil
    end
    local source = content:sub(1, last)
    -- a tag stays part of the key, as it does of a value
    return source, skipped > 0 and source or key, trim(rest)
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
      local source = key
      -- `!t : v` without the blank would be the tag `!t:`
      if key == "?" or behind_tags(key .. " "):find("^%s*$") then
        source = content:sub(1, at - 1)
      end
      return source, key, trim(content:sub(at + 1))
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
---@return boolean|nil doc_start Whether a `---` line stands in front of the content
local function tokenize(text)
  ---@type YamlLine[]
  local lines = {}
  local lineno, comment_line = 0, nil
  local doc_start = false
  for raw_line in (text .. "\n"):gmatch("(.-)\n") do
    lineno = lineno + 1
    local line = raw_line:gsub("\r$", "")
    local content = trim(line)
    -- a lone CR ends a line in YAML; read as text, it would hide what follows
    -- behind a comment or inside a value
    if line:find("\r", 1, true) then
      return nil, "carriage return without a line feed at line " .. lineno
    end
    -- `---` and `...` at column 0 split or end a document; `--- a: 1` would
    -- otherwise become the key `--- a`.
    local marker = line:sub(1, 3)
    -- One bare `---` in front of the content only says where the document
    -- starts; the encoder writes it back.
    local starts = not doc_start and #lines == 0 and marker == "---" and content == "---"
    if starts then
      doc_start = true
    elseif (marker == "---" or marker == "...") and (#line == 3 or line:find("^%s", 4)) then
      return nil,
        "multiple documents and document markers ('"
          .. marker
          .. "') are not supported at line "
          .. lineno
    end
    -- Written without the lines and blanks in front of it, either would open
    -- the document: a mark would be taken off the key, a marker end it.
    if content:sub(1, 3) == BOM or content:find("^%-%s+" .. BOM) then
      return nil, "byte order mark inside the document at line " .. lineno
    end
    marker = content:sub(1, 3)
    if
      (marker == "---" or marker == "...")
      and content:find("^%s", 4)
      and (not lines[1] or leading_spaces(line) <= lines[1].indent)
    then
      return nil,
        "multiple documents and document markers ('"
          .. marker
          .. "') are not supported at line "
          .. lineno
    end
    if content:sub(1, 1) == "#" then
      comment_line = comment_line or lineno
    elseif content ~= "" and not starts then
      if line:find("^ *\t") then
        return nil, "tab in the indentation at line " .. lineno
      end
      lines[#lines + 1] = { indent = leading_spaces(line), content = content, lineno = lineno }
    end
  end
  return lines, comment_line, doc_start
end

---Remember on `tbl` what a plain Lua table cannot say about its source.
---@internal
---@param tbl table
---@param field "__yaml_raw"|"__yaml_keys"|"__yaml_comments"|"__yaml_comment_line"|"__yaml_decoded"|"__yaml_bom"|"__yaml_start"|"__yaml_compact"
---@param key any
---@param value any
local function remember(tbl, field, key, value)
  local meta = getmetatable(tbl)
  if not meta then
    meta = {}
    setmetatable(tbl, meta)
  end
  if
    field == "__yaml_comments"
    or field == "__yaml_decoded"
    or field == "__yaml_start"
    or field == "__yaml_compact"
  then
    meta[field] = true
    return
  end
  if field == "__yaml_comment_line" or field == "__yaml_bom" then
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
  -- The encoder writes a decoded document bare where the strict form would
  -- quote, so a quoted `'[1]'` or `'True'` has to be remembered as well.
  -- A string that reads differently bare or quoted is always noted: a quoted
  -- `'{a: 1}'` is what the encoder writes anyway, but it must not count as bare.
  if
    encode._scalar(value) ~= text
    or encode._bare(value) ~= text
    or (type(value) == "string" and encode._ambiguous(value))
  then
    remember(tbl, "__yaml_raw", key, { value = value, text = text })
  end
end

---Whether a YAML reader takes this spelling of a number for a float.
---@internal
---@param text string
---@return boolean
local function is_float_text(text)
  if text:find("^[-+]?0[xXbB]") then
    return false
  end
  return text:find("[.eE]") ~= nil
end

---Note what a list held when it was read: its remembered spellings belong to
---positions, and only hold while every position still holds the same value.
---`raws` is kept too: a caller that puts another table of spellings on a list
---has moved them along with the items itself.
---@internal
---@param list any[]
local function snapshot(list)
  local meta = getmetatable(list)
  if not meta then
    meta = {}
    setmetatable(list, meta)
  end
  local raws = meta.__yaml_raw
  local items, quoting, numbers = {}, {}, {}
  for i, v in ipairs(list) do
    items[i] = v
    local raw = raws and raws[i]
    if type(v) == "string" then
      local kind = raw and raw.text:find("^[\"']") and "quoted" or "bare"
      quoting[v] = (quoting[v] and quoting[v] ~= kind) and "mixed" or kind
    elseif type(v) == "number" then
      local text = raw and raw.text or encode._scalar(v)
      local known = numbers[v]
      if known == nil then
        numbers[v] = text
      elseif
        known
        and known ~= text
        and (math.abs(v) >= 2 ^ 53 or is_float_text(known) ~= is_float_text(text))
      then
        numbers[v] = false
      end
    end
  end
  meta.__yaml_read = { items = items, quoting = quoting, numbers = numbers, raws = raws }
end

---Note for every string that reads differently when bare or quoted how the
---document wrote it: the encoder needs that where a string was moved to.
---@internal
---@param tbl table
---@param found table<string, "bare"|"quoted"|"mixed">
local function note_strings(tbl, found)
  local meta = getmetatable(tbl)
  local raws = meta and meta.__yaml_raw or {}
  for k, v in pairs(tbl) do
    if type(v) == "string" and encode._ambiguous(v) then
      local kind = raws[k] and raws[k].text:find("^[\"']") and "quoted" or "bare"
      found[v] = (found[v] and found[v] ~= kind) and "mixed" or kind
    elseif type(v) == "table" and not null.is_null(v) then
      note_strings(v, found)
    end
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

  -- A byte order mark is not part of the first key: sorted keys would move it
  -- into the middle of the document. It is put back in front by the encoder.
  local bom = ""
  while text:sub(#bom + 1, #bom + 3) == BOM do
    bom = bom .. BOM
  end

  local lines, first_comment, doc_start = tokenize(text:sub(#bom + 1))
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
  ---@param level integer # Level of the block the child belongs to
  ---@return table|nil child
  ---@return string|nil err
  local function parse_child(indent, under_key, level)
    local line = lines[pos]
    if line and line.indent > indent then
      return parse_block(indent + 1, false, level + 1)
    end
    if under_key and line and line.indent == indent and is_list_item(line.content) then
      return parse_block(indent, true, level + 1)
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
  ---@param level integer # 1 for the outermost block
  ---@param item? { complex: integer|nil } # Set for the map that starts behind a `-`
  ---@return table|nil block
  ---@return string|nil err
  parse_block = function(min_indent, compact, level, item)
    if pos > #lines or lines[pos].indent < min_indent then
      return {}, nil
    end
    if level > MAX_DEPTH then
      return nil,
        ("nesting deeper than %d levels is not supported at line %d"):format(
          MAX_DEPTH,
          lines[pos].lineno
        )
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
        local index = #block + 1

        -- `- !t {a: b}` is a tagged flow collection, not the key `!t {a`
        local key_text, key, val, key_err
        if rest ~= "" and not is_list_item(rest) and not behind_tags(rest):find("^[%[{]") then
          key_text, key, val, key_err = split_key(rest)
        end
        if key_err then
          return fail(key_err)
        end

        -- `- a: 1` opens a map whose further keys line up with `a`. A tab
        -- behind the `-` leaves that column open.
        local offset = #line.content - #rest
        local spaced = key and not line.content:sub(2, offset):find("[^ ]")
        if not spaced then
          pos = pos + 1
        end

        if spaced then
          lines[pos] = { indent = indent + offset, content = rest, lineno = line.lineno }
          local found = {}
          local entry, err = parse_block(indent + offset, false, level + 1, found)
          if not entry then
            return nil, err
          end
          -- `? a: b` is a complex key to YAML: with more lines, its meaning
          -- is not the one read here.
          if found.complex and lines[pos - 1].lineno ~= line.lineno then
            return nil,
              "'? ' keys in a list item over several lines are not supported at line "
                .. found.complex
          end
          remember(entry, "__yaml_compact")
          block[index] = entry
        elseif key then
          local next_line = lines[pos]
          if next_line and next_line.indent > indent then
            return fail("a tab behind '-' in a list item over several lines is not supported")
          end
          local v, source, had_comment, err = parse_scalar(val)
          if err then
            return fail(err)
          end
          note_comment(had_comment, line.lineno)
          local entry = {}
          store_key(entry, key, key_text)
          store(entry, key, v, source)
          block[index] = entry
        elseif rest == "" then
          local child, err = parse_child(indent, false, level)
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
        if item and encode._complex(key_text) then
          item.complex = item.complex or line.lineno
        end

        local v, source, had_comment, err = parse_scalar(rest)
        if err then
          return fail(err)
        end
        note_comment(had_comment, line.lineno)
        if source == "" then
          local child, child_err = parse_child(indent, true, level)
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

    if list_mode then
      snapshot(block)
    end
    return block, nil
  end

  local result, err = parse_block(0, false, 1)
  if err then
    return nil, err
  end
  if pos <= #lines then
    return nil, "bad indentation at line " .. lines[pos].lineno
  end
  remember(result, "__yaml_decoded")
  local found = {}
  note_strings(result, found)
  if next(found) ~= nil then
    getmetatable(result).__yaml_strings = found
  end
  if bom ~= "" then
    remember(result, "__yaml_bom", bom)
  end
  if doc_start then
    remember(result, "__yaml_start")
  end
  if comment_line then
    -- `__yaml_comments` stays a plain `true`: consumers compare it.
    remember(result, "__yaml_comments")
    remember(result, "__yaml_comment_line", comment_line)
  end
  return result, nil
end

-- Whether the text `- s` is read as this very string, i.e. the string may have
-- been written bare in a list.
encode._bare_item = function(s)
  local list = M.simple_parse("- " .. s)
  return list ~= nil and list[1] == s
end

-- What `- text` is read as: a spelling is only written where this is the value.
encode._read_item = function(text)
  if text:find("\n", 1, true) then
    return false
  end
  local list = M.simple_parse("- " .. text)
  if list == nil or #list ~= 1 then
    return false
  end
  return true, list[1]
end

-- Callable module: `yaml.encode(value)` and `yaml.encode.pretty(value)`.
---@type Lib.Yaml.Encode
M.encode = encode

---@type LibYaml
return M
