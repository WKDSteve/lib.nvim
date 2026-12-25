---@module 'lib.lua.yaml.encode'
--- Pure-Lua YAML encoder — the counterpart to `lib.lua.yaml.simple_parse`,
--- covering exactly the same intentionally minimal subset (see this
--- namespace's `init.lua` doc comment): no anchors/aliases, no flow style
--- (`{}`/`[]`), no block scalars (`|`/`>`), no multi-document streams.
---
--- Encoder output is decoder input: every shape below is checked against
--- `simple_parse` in TESTS, not just visually inspected.
---
---   local yaml = require("lib.lua.yaml")
---   yaml.encode({ name = "Ana", tags = { "a", "b" } })
---   -- "name: Ana\ntags:\n  - a\n  - b"
---
--- Semantics:
---   * strings           -> bare when `simple_parse` would read it back
---                          unchanged, single-quoted otherwise (see
---                          `needs_quoting`). A string that was not decoded
---                          from YAML is quoted too where a YAML reader would
---                          take the bare word for something else (`[1]`,
---                          `!x`, `True`, `.inf`); a string containing a newline
---                          or another control character is an error
---                          (nil + err) -- this subset has no block/fold
---                          scalar to represent one
---   * decoded documents  -> a key or unchanged scalar that `simple_parse`
---                          read in another spelling is written in that
---                          spelling; a document that had comments is an
---                          error unless `opts.drop_comments` is true
---   * numbers            -> as `lib.lua.json.encode`: shortest spelling that
---                          reads back the same; NaN, Inf and integers above
---                          2^53 (up to 2^64) are an error
---   * booleans           -> true/false
---   * lib.lua.null.NULL  -> the bare word "null"
---   * tables             -> array-like -> a block sequence ("- item");
---                          map-like -> a block mapping ("key: value"),
---                          object keys sorted for deterministic output
---   * an empty nested table (`{}`) has no representation in this subset
---     (no flow style) -- it is emitted as a bare "key:"/"-" line, which
---     `simple_parse` reads back as `lib.lua.null.NULL`
---   * a map inside a list is emitted as a bare "-" followed by a
---     more-indented block; one that was read as "- a: 1" (plus lines at the
---     column of "a") keeps that form
---   * a decoded document that began with "---" is written with it
---   * a string a decoded document only had quoted stays quoted where it was
---     moved to; one it had both bare and quoted, and that a YAML reader takes
---     for something else when bare, is an error at a new place
---   * a list with a hole (`list[2] = nil`) is an error naming the place; see
---     `hole_in` for how it is told from a map with number keys
---   * a list whose length or values changed since it was read is written
---     without the spellings of its items, which belong to positions; a string
---     in it that may have been a flow collection, a tag or another word
---     (`[1]`, `{a: 1}`, `!x`, `True`) is an error (nil + err)
---   * cycles, functions, userdata (other than NULL), threads -> nil + error
---
--- Errors are reported as `nil, err` — the encoder never throws.

local null = require("lib.lua.null")

local M = {}

local DEFAULT_INDENT = 2

-- Levels of nested blocks, for the encoder and the decoder alike: what is read
-- can be written back. Without a limit a deep table or document would overflow
-- the Lua call stack in the mutual recursion instead of failing with `nil, err`.
local MAX_DEPTH = 200
M._max_depth = MAX_DEPTH

---@class Lib.Yaml.Out
---@field [integer] string The lines written so far
---@field literal boolean Whether strings were not read from YAML
---@field strings table<string, "bare"|"quoted"|"mixed">|nil How the document wrote its ambiguous strings
---@field path (string|integer)[] Keys and indices down to the value being written

---@internal
--- Contiguous positive integer keys starting at 1 (Lua array semantics) --
--- same definition every other lib.lua encoder/decoder in this repo uses.
---@param v any
---@return boolean
local function is_array_like(v)
  if type(v) ~= "table" then
    return false
  end
  local i = 0
  for _ in pairs(v) do
    i = i + 1
    if v[i] == nil then
      return false
    end
  end
  return true
end

local BARE_LOOKS_LIKE =
  { ["true"] = true, ["false"] = true, ["null"] = true, ["~"] = true, [""] = true }

---@internal
--- Whether a bare (unquoted) scalar string would round-trip through
--- `simple_parse`'s `coerce_scalar` unchanged. If not, it must be quoted.
---@param s string
---@return boolean
local function needs_quoting(s)
  if BARE_LOOKS_LIKE[s] then
    return true
  end
  if tonumber(s) ~= nil then
    return true
  end
  if s:find(":%s") or s:sub(-1) == ":" then
    return true
  end
  -- a comment, an anchor/alias or a block scalar header to the decoder
  if s:find("%s#") or s:find("^[&*]") or s:find("^[|>][-+%d]*$") then
    return true
  end
  if s:sub(1, 1) == "-" and (s == "-" or s:sub(2, 2) == " ") then
    return true -- looks like a list-item marker, not a plain hyphenated word
  end
  if s:sub(1, 1) == "#" then
    return true -- would be read as a comment line
  end
  local first = s:sub(1, 1)
  if first == "'" or first == '"' or s:find("^%s") or s:find("%s$") then
    return true
  end
  return false
end

---@internal
---@param n number
---@return string|nil encoded
---@return string|nil err
local function encode_number(n)
  if n ~= n then
    return nil, "cannot encode NaN; give lib.lua.null.NULL or a string"
  end
  if n == math.huge or n == -math.huge then
    return nil, "cannot encode Infinity; give lib.lua.null.NULL or a string"
  end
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
    return nil,
      ("cannot encode %.17g: integers beyond 2^53 are not exact; give it as a string"):format(n)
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

-- Words a YAML 1.2 reader takes for a bool, null or float in any of these spellings.
local OTHER_WORDS = {
  True = true,
  TRUE = true,
  False = true,
  FALSE = true,
  Null = true,
  NULL = true,
  [".nan"] = true,
  [".NaN"] = true,
  [".NAN"] = true,
}

---@internal
--- Whether a YAML reader would not take the bare word `s` for this string,
--- although `simple_parse` does (it keeps flow collections and tags as text).
---@param s string
---@return boolean
local function reads_as_other(s)
  if OTHER_WORDS[s] or s == "?" or s:find("^[?%-]%s") or s:find("^0o[0-7]+$") then
    return true
  end
  if s:find("^[%[%]{},!%%@`|>]") then
    return true
  end
  local unsigned = s:gsub("^[-+]", "")
  return unsigned == ".inf" or unsigned == ".Inf" or unsigned == ".INF"
end

---@internal
--- Encode a scalar (not a table) value.
---@param v any
---@param literal boolean # the string was not read from YAML: quote what would read as something else
---@return string|nil encoded
---@return string|nil err
local function encode_scalar(v, literal)
  if null.is_null(v) then
    return "null", nil
  end
  local t = type(v)
  if t == "boolean" then
    return v and "true" or "false", nil
  end
  if t == "number" then
    return encode_number(v)
  end
  if t == "string" then
    if v:find("\n", 1, true) or v:find("\r", 1, true) then
      -- This subset has no block/fold scalar form (see the module doc
      -- comment): a literal newline inside a single-quoted or bare scalar
      -- would break onto its own physical line with no key/indent prefix,
      -- producing text `simple_parse` cannot read back -- reject instead of
      -- silently emitting YAML the module's own decoder would choke on.
      return nil,
        "cannot encode a string containing a newline in this YAML subset; remove the line break"
    end
    if v:find("[%z\1-\8\11-\31]") then
      return nil,
        "cannot encode a string containing a control character in this YAML subset; remove it"
    end
    -- Bare flow and tag text is for what was read; a string set since then may
    -- look like one and not read back (`[a`, `!t |`, `!x &y`).
    local broken = not literal and M._reads_back and v:find("^[%[{!?]") and not M._reads_back(v)
    if needs_quoting(v) or (literal and reads_as_other(v)) or broken then
      return "'" .. v:gsub("'", "''") .. "'", nil
    end
    return v, nil
  end
  return nil,
    "cannot encode scalar of type '"
      .. t
      .. "'; give a string, number, boolean, table or lib.lua.null.NULL"
end

---@internal
--- A map key as written: quoted only where the bare word would be read as
--- something else.
---@param k any
---@return string|nil encoded
---@return string|nil err
local function encode_key(k)
  -- A number key is spelled like a number value: `tostring` keeps 14 digits
  -- and would turn two keys into one.
  if type(k) == "number" and k ~= math.huge and k ~= -math.huge then
    return encode_number(k)
  end
  local s = tostring(k)
  if s:find("[%z\1-\8\10-\31]") then
    return nil, "cannot encode a key containing a newline or control character; rename the key"
  end
  if
    s == ""
    or s == "-"
    or s == "?"
    or s:find("^[?%-]%s")
    or s:find("^[\"'%[%]{},#&*!%%@`|>]")
    or s:find("^%s")
    or s:find("%s$")
    or s:find(":%s")
    or s:sub(-1) == ":"
    or s:find("%s#")
    or s:find("^%-%-%-%s")
    or s:find("^%.%.%.%s")
  then
    return "'" .. s:gsub("'", "''") .. "'", nil
  end
  return s, nil
end

---@internal
--- Whether a key spelled this way is a `? ` (complex) key to YAML.
---@param head string
---@return boolean
local function is_complex_key(head)
  return head == "?" or head:find("^%?%s") ~= nil or head:find("^!%S*%s+%?%s") ~= nil
end

-- Words YAML 1.1 reads as a bool, and forms it reads as a number or date: the
-- quoted word is a string to every reader, the bare one is not.
local YAML11_WORDS = {}
for word in ("y Y n N yes Yes YES no No NO on On ON off Off OFF"):gmatch("%S+") do
  YAML11_WORDS[word] = true
end

---@internal
---@param s string
---@return boolean
local function differs_in_yaml11(s)
  return YAML11_WORDS[s] == true
    or s:find("^[-+]?%d[%d_]*:[0-5]?%d") ~= nil
    -- `1_000`, `1_000.5`, `0x_1F`: digits with `_` are a number there
    or (s:find("_") ~= nil and s:find("^[-+]?%.?%d") ~= nil and tonumber((s:gsub("_", ""))) ~= nil)
    or s:find("^%d%d%d%d%-%d%d?%-%d%d?") ~= nil
end

---@internal
--- Whether `list` no longer holds, position by position, what was read. A table
--- only has to be a table still: it carries its own metadata, and the list has
--- no spelling for it.
---@param list table
---@param read any[]
---@return boolean
local function has_changed(list, read)
  local n = 0
  for _ in pairs(list) do
    n = n + 1
  end
  if n ~= #read then
    return true
  end
  for i = 1, n do
    local now, was = list[i], read[i]
    local tables = type(now) == "table"
      and type(was) == "table"
      and not null.is_null(now)
      and not null.is_null(was)
    if now ~= was and not tables then
      return true
    end
  end
  return false
end

---@internal
---@param s string
---@return boolean
local function reads_as_list_or_other(s)
  return reads_as_other(s) and (not M._bare_item or M._bare_item(s))
end

---@internal
--- Where `path` points, for an error: `a.b[2]`.
---@param path (string|integer)[]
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

---@internal
--- Add the place to a "cannot encode" error, in front of its way out. Other
--- errors name their place themselves.
---@param err string
---@param path (string|integer)[]
---@return string
local function located(err, path)
  if err:find("^cannot encode ") == nil then
    return err
  end
  local what, way = err:match("^([^;]*)(.*)$")
  return what .. " at " .. place(path) .. way
end

---@internal
--- The refusal for item `index` of a list whose spellings no longer fit, with
--- the way out: the caller states the spellings. A list that is a map by now
--- only takes them once it has forgotten what was read.
---@param what string
---@param index any
---@param path (string|integer)[] # Where the list is
---@param is_map boolean
---@return string
local function moved_refusal(what, index, path, is_map)
  -- the added key of a list that is a map by now is a string
  local key = type(index) == "string" and ("%q"):format(index) or tostring(index)
  return ("cannot write list item %s%s of the list at %s: the list changed since it was read, %s; to write it, "):format(
    tostring(index),
    what.item,
    place(path),
    what.why
  ) .. (is_map and "set __yaml_read = nil and" or "set") .. (" a new __yaml_raw table on the list's metatable with [%s] = { value = the item, text = its YAML spelling }, and likewise for every other item whose spelling is to stay"):format(
    key
  )
end

---@internal
--- A string of a decoded document that has no spelling at this place: it is
--- new, or it was moved here. One that was only read quoted stays quoted.
---@param s string
---@param out Lib.Yaml.Out
---@return string|nil encoded
---@return string|nil err
local function encode_unspelled(s, out)
  local how = out.strings and out.strings[s]
  if how ~= "quoted" and how ~= "mixed" then
    local text, err = encode_scalar(s, false)
    -- Flow or tag text that was read bare stays bare where the list item `- s`
    -- reads back as exactly it, also with a `: ` or ` #` in it.
    if text and text ~= s and how == "bare" and s:find("^[%[{!]") and M._bare_item(s) then
      return s, nil
    end
    return text, err
  end
  if how == "mixed" and reads_as_list_or_other(s) then
    return nil,
      (
        "cannot write %q at %s: the document had it both bare and quoted; to write it, give "
        .. "__yaml_raw[its key or index] = { value = the string, text = its YAML spelling } "
        .. "on the metatable of the table that holds it (add either if it is missing)"
      ):format(s, place(out.path))
  end
  local text, err = encode_scalar(s, true)
  if not text then
    return nil, err
  end
  return "'" .. s:gsub("'", "''") .. "'", nil
end

---@internal
--- A list by its keys, but with a gap: only whole numbers from 1 on, which start
--- at 1, fill at least half of the slots, or were read as a list. A table with
--- few, far-apart numbers (status codes, years) is a map.
---@param tbl table
---@param read_as_list boolean
---@return integer|nil hole # the first missing index
---@return integer|nil highest # the highest key, when there is a hole
local function hole_in(tbl, read_as_list)
  local count, highest = 0, 0
  for k in pairs(tbl) do
    if type(k) ~= "number" or k < 1 or k % 1 ~= 0 or k == math.huge then
      return nil
    end
    count = count + 1
    highest = math.max(highest, k)
  end
  if count == highest or not (read_as_list or tbl[1] ~= nil or highest <= 2 * count) then
    return nil
  end
  local i = 1
  while tbl[i] ~= nil do
    i = i + 1
  end
  return i, highest
end

---@internal
--- A string in a changed list, written without any remembered spelling.
---@param s string
---@param index any
---@param quoting table<string, "bare"|"quoted"|"mixed"> # How the list's strings were written
---@param strings table<string, "bare"|"quoted"|"mixed">|nil # The same for the document
---@param path (string|integer)[] # Where the list is
---@param is_map boolean # The list is a map by now
---@return string|nil encoded
---@return string|nil err
local function encode_moved(s, index, quoting, strings, path, is_map)
  local ambiguous = reads_as_list_or_other(s)
  -- The list's own spelling wins; a word it never had is quoted if the
  -- document had it quoted anywhere.
  local elsewhere = strings and strings[s]
  local how = differs_in_yaml11(s)
    and (quoting[s] or ((elsewhere == "quoted" or elsewhere == "mixed") and "quoted"))
  if ambiguous or how == "mixed" then
    local what = { item = (" %q"):format(s), why = "so it is unknown whether it was quoted" }
    return nil, moved_refusal(what, index, path, is_map)
  end
  if how == "quoted" then
    return "'" .. s:gsub("'", "''") .. "'", nil
  end
  return encode_scalar(s, true)
end

---@internal
--- Whether `text`, read back as a list item, is exactly `value`: same type, same
--- value (and the same sign of zero).
---@param text string
---@param value any
---@return boolean
local function reads_back_as(text, value)
  if not M._read_item then
    return false
  end
  local found, read = M._read_item(text)
  if not found then
    return false
  end
  if null.is_null(value) or null.is_null(read) then
    return null.is_null(value) and null.is_null(read)
  end
  if type(read) ~= type(value) or read ~= value then
    return false
  end
  return value ~= 0 or 1 / read == 1 / value
end

---@internal
--- The spelling for a number in a changed list. Unlike a string's, it goes with
--- the value: `1.0` stays a float and an integer beyond 2^53 keeps its digits.
---@param n number
---@param index any
---@param numbers table<number, string|false> # false: read in forms that differ in type or digits
---@param path (string|integer)[] # Where the list is
---@param is_map boolean # The list is a map by now
---@return { value: number, text: string }|nil raw # nil: write it the default way
---@return string|nil err
local function moved_number(n, index, numbers, path, is_map)
  local text = numbers[n]
  if text == false then
    local what = { item = "", why = ("and it had %.17g in forms that differ"):format(n) }
    return nil, moved_refusal(what, index, path, is_map)
  end
  if text and reads_back_as(text, n) then
    return { value = n, text = text }, nil
  end
  return nil, nil
end

local emit_map, emit_array, emit_value

---@internal
--- The list item for a map that was read as `- a: 1`: the first line of the
--- map goes behind the `-`. Falls back to the bare `-` where `simple_parse`
--- would not read that back: a `[`/`{` behind the dash is a flow collection,
--- and a `? ` key does not go with further lines.
---@param map table
---@param width integer
---@param level integer
---@param seen table
---@param out Lib.Yaml.Out
---@return string|nil err
local function emit_compact(map, width, level, seen, out)
  local start = #out + 1
  local err = emit_map(map, width, level + 1, seen, out)
  if err then
    return err
  end
  local pad = string.rep(" ", level * width)
  local first = out[start]:sub((level + 1) * width + 1)

  local node = first
  while true do
    local rest = node:match("^!%S*%s+(.*)$") or node:match("^%?%s+(.*)$")
    if not rest then
      break
    end
    node = rest
  end
  local bare = width < 2 or width % 1 ~= 0 or node:find("^[%[{]") ~= nil
  if not bare and #out > start then
    -- quoted spellings start with a quote, and a built key is quoted by then
    local meta = getmetatable(map) or {}
    for _, head in pairs(meta.__yaml_keys or {}) do
      bare = bare or is_complex_key(head)
    end
  end

  if bare then
    table.insert(out, start, pad .. "-")
  else
    out[start] = pad .. "-" .. string.rep(" ", width - 1) .. first
  end
  return nil
end

--- Append the encoded line(s) for `v` at `level`, under `head` (a map key)
--- or as a plain list item when `head` is nil.
---@internal
---@param v any
---@param head string|nil
---@param width integer
---@param level integer
---@param seen table
---@param out Lib.Yaml.Out
---@param raw? { value: any, text: string } # Source spelling of a decoded scalar
---@return string|nil err
emit_value = function(v, head, width, level, seen, out, raw)
  local pad = string.rep(" ", level * width)
  local label = head and (head .. ":") or "-"

  -- Only while the value is still the one that was read.
  if raw and raw.value == v then
    out[#out + 1] = raw.text == "" and (pad .. label) or (pad .. label .. " " .. raw.text)
    return nil
  end

  if null.is_null(v) then
    out[#out + 1] = pad .. label .. " null"
    return nil
  end

  if type(v) == "table" then
    if next(v) == nil then
      -- Empty table: no inline ("[]"/"{}") form in this subset -- see the
      -- module doc comment on why this reads back as an explicit null.
      out[#out + 1] = pad .. label
      return nil
    end
    out[#out + 1] = pad .. label
    if is_array_like(v) then
      return emit_array(v, width, level + 1, seen, out)
    end
    return emit_map(v, width, level + 1, seen, out)
  end

  local s, err
  if type(v) == "string" and not out.literal then
    s, err = encode_unspelled(v, out)
  else
    s, err = encode_scalar(v, out.literal)
  end
  if not s then
    return located(err, out.path)
  end
  out[#out + 1] = pad .. label .. " " .. s
  return nil
end

---@internal
---@param tbl table
---@param width integer
---@param level integer
---@param seen table
---@param out Lib.Yaml.Out
---@return string|nil err
emit_map = function(tbl, width, level, seen, out)
  -- `level` counts from 0: this block is number `level + 1`
  if level >= MAX_DEPTH then
    return ("max nesting depth (%d) exceeded"):format(MAX_DEPTH)
  end
  if seen[tbl] then
    return located("cannot encode cyclic table; remove the reference back", out.path)
  end
  seen[tbl] = true

  local meta = getmetatable(tbl) or {}
  local hole, highest = hole_in(tbl, meta.__yaml_read ~= nil)
  if hole then
    -- The decoder only reads text keys, so that is the way to write such a map.
    return (
      "cannot write the list at %s: item %d is missing (a hole); "
      .. 'if this is a map with number keys, give the keys as text (["%d"])'
    ):format(place(out.path), hole, highest)
  end

  local keys = {}
  for k in pairs(tbl) do
    keys[#keys + 1] = k
  end
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)

  local spelled, raws = meta.__yaml_keys or {}, meta.__yaml_raw or {}
  -- A list that is a map by now: its spellings belong to positions.
  local was_list = meta.__yaml_read
  if was_list then
    raws = {}
  end
  local names = {}
  for _, k in ipairs(keys) do
    -- `[1]` and `["1"]` are one key in the text: it could not be read back
    local name = type(k) == "number" and encode_number(k) or tostring(k)
    if names[name] then
      return ('cannot write the map at %s: two keys are written as "%s"; rename or remove one of them'):format(
        place(out.path),
        name
      )
    end
    names[name] = true
    local head = spelled[k]
    if not head then
      local key_err
      head, key_err = encode_key(k)
      if not head then
        return located(key_err, out.path)
      end
    end
    local raw = raws[k]
    if was_list and type(tbl[k]) == "string" then
      local text, moved_err = encode_moved(tbl[k], k, was_list.quoting, out.strings, out.path, true)
      if not text then
        -- an error of the scalar itself (a newline) is at the item
        out.path[#out.path + 1] = tostring(k)
        return located(moved_err, out.path)
      end
      raw = { value = tbl[k], text = text }
    elseif was_list and type(tbl[k]) == "number" then
      local found, moved_err = moved_number(tbl[k], k, was_list.numbers, out.path, true)
      if moved_err then
        return moved_err
      end
      raw = found
    end
    out.path[#out.path + 1] = tostring(k)
    local err = emit_value(tbl[k], head, width, level, seen, out, raw)
    if err then
      return err
    end
    out.path[#out.path] = nil
  end

  seen[tbl] = nil
  return nil
end

---@internal
---@param arr any[]
---@param width integer
---@param level integer
---@param seen table
---@param out Lib.Yaml.Out
---@return string|nil err
emit_array = function(arr, width, level, seen, out)
  if level >= MAX_DEPTH then
    return ("max nesting depth (%d) exceeded"):format(MAX_DEPTH)
  end
  if seen[arr] then
    return located("cannot encode cyclic table; remove the reference back", out.path)
  end
  seen[arr] = true

  local meta = getmetatable(arr) or {}
  local raws = meta.__yaml_raw or {}
  local read = meta.__yaml_read
  -- Another table of spellings than the one read: the caller moved them along
  -- with the items (data.nvim's filter does).
  local carried = read ~= nil and meta.__yaml_raw ~= read.raws
  local changed = read ~= nil and not carried and has_changed(arr, read.items)
  if changed then
    raws = {}
  end

  for i = 1, #arr do
    -- A map read as "- key: value" keeps that form; any other table is a
    -- bare "-" followed by a more-indented block.
    local item = arr[i]
    local item_meta = type(item) == "table" and getmetatable(item)
    local err
    out.path[#out.path + 1] = i
    if item_meta and item_meta.__yaml_compact and next(item) ~= nil and not is_array_like(item) then
      err = emit_compact(item, width, level, seen, out)
    else
      local raw = raws[i]
      -- A spelling the caller moved is only used while it reads back as the
      -- value now at this place.
      if carried and raw and not (raw.value == item and reads_back_as(raw.text, item)) then
        raw = nil
      end
      -- an item without a spelling of its own in a list that moved
      local moved = changed or (carried and not raw)
      if moved and type(item) == "string" then
        local quoting, strings = read.quoting, out.strings
        if carried then
          -- No spelling means bare, unless the list only had it quoted. What
          -- the rest of the document says counts for a word new to the list.
          strings = quoting[item] == nil and strings or nil
          quoting = { [item] = quoting[item] == "quoted" and "quoted" or nil }
        end
        local list_path = { unpack(out.path, 1, #out.path - 1) }
        local text, moved_err = encode_moved(item, i, quoting, strings, list_path, false)
        if not text then
          return located(moved_err, out.path)
        end
        raw = { value = item, text = text }
      elseif changed and type(item) == "number" then
        local list_path = { unpack(out.path, 1, #out.path - 1) }
        local found, moved_err = moved_number(item, i, read.numbers, list_path, false)
        if moved_err then
          return moved_err
        end
        raw = found
      end
      err = emit_value(item, nil, width, level, seen, out, raw)
    end
    if err then
      return err
    end
    out.path[#out.path] = nil
  end

  seen[arr] = nil
  return nil
end

--- Encode a Lua value as YAML text (this repo's minimal subset).
---@param value any
---@param opts? { indent?: integer, drop_comments?: boolean }
---@return string|nil encoded
---@return string|nil err
function M.encode(value, opts)
  opts = opts or {}
  local width = opts.indent
  if type(width) ~= "number" or width < 1 then
    width = DEFAULT_INDENT
  end

  if type(value) ~= "table" then
    return encode_scalar(value, true)
  end

  local meta = getmetatable(value)
  if meta and meta.__yaml_comments and not opts.drop_comments then
    local at = meta.__yaml_comment_line and (" (first at line %d)"):format(meta.__yaml_comment_line)
      or ""
    return nil,
      "the source document has comments"
        .. at
        .. ", which cannot be written back (opts.drop_comments writes without them)"
  end

  local bom = meta and meta.__yaml_bom or ""
  local start = meta and meta.__yaml_start
  if next(value) == nil then
    -- Mirrors simple_parse("") == {} -- the empty document round-trips.
    return bom .. (start and "---" or ""), nil
  end

  -- In a decoded document a flow collection or tag is a string holding its
  -- source text, and stays bare. Not in a list that changed: see `encode_moved`.
  local out = {
    literal = not (meta and meta.__yaml_decoded),
    strings = meta and meta.__yaml_strings,
    path = {},
  }
  local seen = {}
  local err
  if is_array_like(value) then
    err = emit_array(value, width, 0, seen, out)
  else
    err = emit_map(value, width, 0, seen, out)
  end
  if err then
    return nil, err
  end
  return bom .. (start and "---\n" or "") .. table.concat(out, "\n"), nil
end

-- The decoder asks how the encoder would write a key or scalar. The strict
-- answer: whatever it would quote keeps its spelling, so that a part of the
-- document encoded on its own is written as it was read.
M._scalar = function(v)
  return encode_scalar(v, true)
end
M._key = encode_key
-- Which strings the decoder notes, and which it keeps the bare spelling of.
M._yaml11 = differs_in_yaml11
M._ambiguous = function(s)
  return reads_as_other(s) or differs_in_yaml11(s)
end
M._complex = is_complex_key
-- What a decoded document gets for a value without a remembered spelling.
M._bare = function(v)
  return encode_scalar(v, false)
end

--- Convenience alias: `indent` is already this encoder's only style knob
--- (unlike JSON, there is no compact-vs-pretty distinction -- YAML has no
--- single-line block form), kept for API symmetry with
--- `lib.lua.json.encode.pretty`.
---@param value any
---@param opts? { indent?: integer }
---@return string|nil encoded
---@return string|nil err
function M.pretty(value, opts)
  return M.encode(value, opts)
end

-- The module itself is callable: `yaml.encode(value)` and
-- `yaml.encode.pretty(value)` both work, mirroring lib.lua.json.encode.
setmetatable(M, {
  __call = function(_, value, opts)
    return M.encode(value, opts)
  end,
})

---@type Lib.Yaml.Encode
return M
