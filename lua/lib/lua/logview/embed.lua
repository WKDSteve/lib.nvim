---@module 'lib.lua.logview.embed'
--- JSON and XML inside a log message: find it, decode it, summarise it, and turn
--- it into the body part an entry unfolds to.
---
--- Shared by the formats (BrowserStack, Appium): a WebDriver answer looks the same
--- whichever log carries it -- `{"sessionId":…,"value":…}`, where `value` may be a
--- page source dump, an error object, or anything else.
---
--- Pure apart from the JSON decoder (`json.decode`).

local json = require("lib.lua.logview.json")

local M = {}

--- Longest summary of a JSON value on a head row.
M.BRIEF = 120

--- A string at least this long made only of base64 characters (a screenshot) is
--- summarised by its length.
M.BASE64_MIN = 200

--- How many `{`/`[` of a message `find` tries before it gives up. A message has
--- a handful of brackets before its payload (`Proxying [POST /element] to [POST …]
--- with body: {…}`); each try that fails costs a decode, so the count is capped.
M.MAX_TRIES = 6

--- Decode a JSON text; `nil, err` instead of raising (a cut line is common).
---@param text string
---@return any|nil value
---@return string|nil err
function M.decode(text)
  local ok, value = json.decode(text)
  if ok then
    return value
  end
  return nil, (tostring(value):gsub("^.-:%d+: ", ""))
end

--- Whether a value is an Android/iOS page source dump.
---@param value any
---@return boolean
function M.is_page_source(value)
  return type(value) == "string"
    and (value:find("^%s*<%?xml") ~= nil or value:find("^%s*<hierarchy") ~= nil)
end

--- Count the element tags of an XML text without parsing it (the head row's number;
--- the parse waits until the entry is unfolded).
---@param xml string
---@return integer
function M.count_nodes(xml)
  local _, n = xml:gsub("<[%a_][%w_%.%-%$]*[%s/>]", "")
  return n
end

--- A short, single-line rendering of a JSON value for a head row.
---@param value any
---@param max? integer  default `M.BRIEF`
---@return string
function M.brief(value, max)
  max = max or M.BRIEF
  local s
  if value == nil or json.is_null(value) then
    s = "null"
  elseif type(value) == "string" and #value > M.BASE64_MIN and value:find("^[%w+/=%s]+$") then
    s = ("<base64, %d chars>"):format(#value)
  elseif type(value) == "string" then
    s = '"' .. value:gsub("[\r\n]+", " ") .. '"'
  elseif type(value) == "table" then
    local ok, enc = pcall(json.encode, value)
    s = ok and enc or "{…}"
  else
    s = tostring(value)
  end
  if #s > max then
    s = s:sub(1, max) .. "…"
  end
  return s
end

--- The answer inside a WebDriver envelope: `value` of `{"sessionId":…,"value":…}`;
--- anything else is its own answer.
---@param value any
---@return any
function M.unwrap(value)
  if type(value) == "table" and not json.is_list(value) and value.sessionId ~= nil then
    local inner = value.value
    if inner == nil then
      inner = json.null()
    end
    return inner
  end
  if type(value) == "table" and not json.is_list(value) and value.value ~= nil then
    return value.value
  end
  return value
end

--- The summary of a WebDriver answer: an error with its message, a page source
--- with its node count, else the value itself, short.
---@param value any  the unwrapped answer
---@return string text
---@return Lib.Logview.Level|nil level
function M.response_text(value)
  if type(value) == "table" and value.error then
    local msg = type(value.message) == "string" and value.message:gsub("[\r\n]+", " ") or ""
    if #msg > 160 then
      msg = msg:sub(1, 160) .. "…"
    end
    return ("error: %s%s"):format(tostring(value.error), msg ~= "" and (" — " .. msg) or ""),
      "error"
  end
  if M.is_page_source(value) then
    return ("page source · %d nodes"):format(M.count_nodes(value)), nil
  end
  return M.brief(value), nil
end

--- The body part a JSON value unfolds to: a page source becomes its own kind, a
--- table a JSON tree; a scalar has nothing to unfold.
---@param label string
---@param value any
---@param src integer
---@return Lib.Logview.Body|nil
function M.body_of(label, value, src)
  if M.is_page_source(value) then
    return { kind = "pagesource", label = label .. " · page source", src = src, value = value }
  end
  if type(value) == "table" and next(value) ~= nil then
    return { kind = "json", label = label, src = src, value = value }
  end
  return nil
end

--- The first JSON object or array that runs to the end of `text`
--- (`… with args: [null,{…}]`, `… status 200: {…}`).
---
--- Tries the first `M.MAX_TRIES` brackets; a bracket inside a word
--- (`[GET /source]`) fails fast because the decoder stops at the first byte it
--- cannot read.
---@param text string
---@return any|nil value  nil: no JSON that runs to the end
---@return integer|nil at  byte where it starts
function M.find_json(text)
  local pos, tries = 1, 0
  while tries < M.MAX_TRIES do
    local at = text:find("[%[{]", pos)
    if not at then
      return nil
    end
    tries = tries + 1
    local value = M.decode(text:sub(at))
    if value ~= nil and type(value) == "table" then
      return value, at
    end
    pos = at + 1
  end
  return nil
end

local UNESCAPE = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", n = "\n", r = "\r", t = "\t" }

--- The text of a JSON string literal whose quotes were lost (a message cut in the
--- middle of it): `\"` -> `"`, `\r\n` -> a line break. Unknown escapes stay.
---@param s string
---@return string
function M.unescape(s)
  return (s:gsub("\\(.)", UNESCAPE))
end

--- Close an XML text that was cut off: drop the half tag at the end, then close
--- every element still open, innermost first. `cut` says whether anything was
--- missing; a complete text comes back as it is.
---@param xml string
---@return string xml
---@return boolean cut
function M.close_xml(xml)
  local last = 0
  for i = #xml, 1, -1 do
    if xml:byte(i) == 62 then -- ">"
      last = i
      break
    end
  end
  local body = xml:sub(1, last)
  local stack = {}
  for close, name, self_close in body:gmatch("<(/?)([%a_][%w_%.%-%$:]*)[^<>]-(/?)>") do
    if close == "/" then
      if stack[#stack] == name then
        stack[#stack] = nil
      end
    elseif self_close ~= "/" then
      stack[#stack + 1] = name
    end
  end
  if last == #xml and #stack == 0 then
    return xml, false
  end
  local tail = {}
  for i = #stack, 1, -1 do
    tail[#tail + 1] = "</" .. stack[i] .. ">"
  end
  return body .. table.concat(tail), true
end

--- Where an XML document starts in `text` (`<?xml`, `<hierarchy`), or nil.
---@param text string
---@return integer|nil
function M.find_xml(text)
  return text:find("<%?xml", 1) or text:find("<hierarchy[%s>]", 1)
end

-- ── Serilog templates and payloads in a message (server formats) ────────

--- Longest message searched for a payload. A message is bounded by the file
--- (`logs.MAX_FILE_BYTES`); this keeps one giant inline dump from being decoded
--- up to `MAX_TRIES` times at parse time (SEC-32). Longer messages stay text.
M.MAX_PAYLOAD = 512 * 1024

--- A property value as Serilog's literal text output shows it: strings bare,
--- `null`, numbers and booleans as they are, tables as compact JSON.
---@param v any
---@return string
local function show(v)
  if v == nil or json.is_null(v) then
    return "null"
  end
  local t = type(v)
  if t == "string" then
    return v
  end
  if t == "table" then
    local ok, enc = pcall(json.encode, v)
    return ok and enc or "{…}"
  end
  return tostring(v)
end

--- Fill a Serilog message template. `{{`/`}}` are literal braces; `{Name}`,
--- `{@Name}`, `{$Name}`, `{Name,10}` and `{Name:format}` take the property; a hole
--- without a property stays as written. One pass over the template.
---@param template string
---@param props table|nil
---@return string
function M.fill(template, props)
  if type(template) ~= "string" then
    return ""
  end
  props = type(props) == "table" and props or {}
  if not template:find("[{}]") then
    return template
  end
  local out = {}
  local pos, len = 1, #template
  -- The next `}` after a `{`, found once and reused by every `{` before it: without
  -- this, `{ { { … }` or many `{` and no `}` rescan the rest once per brace (SEC-32).
  local close_at = 0 ---@type integer|false
  while pos <= len do
    local b = template:find("[{}]", pos)
    if not b then
      out[#out + 1] = template:sub(pos)
      break
    end
    out[#out + 1] = template:sub(pos, b - 1)
    local c = template:sub(b, b)
    if template:sub(b + 1, b + 1) == c then
      out[#out + 1] = c
      pos = b + 2
    elseif c == "}" then
      out[#out + 1] = c
      pos = b + 1
    else
      if close_at ~= false and close_at <= b then
        close_at = template:find("}", b + 1, true) or false
      end
      local close = close_at or nil
      -- `{Name}`, `{Name,10}`, `{Name:fmt}`: the name right after the brace, then the
      -- hole closes at `close` with no other `{` in between. Each look reaches only to
      -- the next brace, so the scans over the template do not overlap.
      local name, after = template:match("^[@$]?([%w_]+)()", b + 1)
      local next_open = close and template:find("{", b + 1, true)
      local sep = after and template:sub(after, after)
      if
        name
        and close
        and (not next_open or next_open > close)
        and (sep == "}" or sep == "," or sep == ":")
      then
        local v = props[name]
        out[#out + 1] = v ~= nil and show(v) or template:sub(b, close)
        pos = close + 1
      else
        out[#out + 1] = c
        pos = b + 1
      end
    end
  end
  return table.concat(out)
end

--- Optional modules looked up so far: the module, or false when it is missing. A
--- failed `require` searches the whole `package.path` again on every call, and
--- `payload` asks once per message with a brace.
---@type table<string, table|false>
local optional = {}

---@param name string
---@return table|nil
local function try_require(name)
  local mod = optional[name]
  if mod == nil then
    local ok, m = pcall(require, name)
    mod = ok and type(m) == "table" and m or false
    optional[name] = mod
  end
  return mod or nil
end

--- `json`, `xml` or nil for a payload text.
---@param text string
---@return "json"|"xml"|nil
local function classify(text)
  local detect = try_require("data.detect")
  if detect and type(detect.from_text) == "function" then
    local ok, fmt = pcall(detect.from_text, text)
    if ok and (fmt == "json" or fmt == "xml") then
      return fmt
    end
    if ok then
      return nil
    end
  end
  local c = text:sub(1, 1)
  if c == "{" or c == "[" then
    return "json"
  end
  if c == "<" then
    return "xml"
  end
  return nil
end

--- Pretty lines of an XML text, or nil when it is not XML.
---@param text string
---@return string[]|nil
local function xml_lines(text)
  local data_xml = try_require("data.format.xml")
  if data_xml then
    local ok, value = pcall(data_xml.decode, text)
    if ok and value ~= nil then
      local ok2, lines = pcall(data_xml.render, value, "pretty")
      if ok2 and type(lines) == "table" then
        return lines
      end
    end
    return nil
  end
  local xml = require("lib.lua.xml")
  local ok, value = pcall(xml.decode, text)
  if not ok or value == nil then
    return nil
  end
  local ok2, str = pcall(xml.encode.pretty, value, { indent = 2 })
  if not ok2 or type(str) ~= "string" then
    return nil
  end
  return json.lines(str)
end

--- A JSON or XML payload that ends a message, as a body part: JSON through
--- `find_json` (unfolds as a tree), XML -- classified by data.nvim's
--- `data.detect.from_text` when installed -- pretty-printed into lines.
---@param text string
---@param src integer  original line of the message
---@return Lib.Logview.Body|nil part
function M.payload(text, src)
  if type(text) ~= "string" or #text > M.MAX_PAYLOAD then
    return nil
  end
  local value = M.find_json(text)
  if type(value) == "table" and next(value) ~= nil then
    return { kind = "json", label = "embedded JSON", src = src, value = value }
  end
  local from = text:find("<", 1, true)
  if not from then
    return nil
  end
  local stop = #text
  while stop > from and text:byte(stop) <= 32 do
    stop = stop - 1
  end
  if text:sub(stop, stop) ~= ">" then
    return nil
  end
  local xml = text:sub(from, stop)
  if classify(xml) ~= "xml" then
    return nil
  end
  local lines = xml_lines(xml)
  if lines and #lines > 1 then
    return { kind = "lines", label = "embedded XML", src = src, value = lines }
  end
  return nil
end

return M
