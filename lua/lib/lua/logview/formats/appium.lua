---@module 'lib.lua.logview.formats.appium'
--- Appium server logs (format F3 of the log-view notes), in either of the two
--- shapes Appium writes. As NDJSON: one JSON object per line, the log line itself
--- in `message`.
---
---   {"level":"VERBOSE","message":"[HTTP] --> GET /wd/hub/session/<id>/source","timestamp":"2026-10-12 11:45:04.296"}
---   {"level":"VERBOSE","message":"[debug] [WD Proxy] Got response with status 200: {\"sessionId\":…,\"value\":\"<?xml …\"}",…}
---   {"level":"VERBOSE","message":"[HTTP] <-- GET /wd/hub/session/<id>/source 200 135 ms - 34685",…}
---
--- The prefixes of `message` say who wrote the line: `[debug]` (the level) and
--- one source tag (`[HTTP]`, `[WD Proxy]`, `[W3C (b6d81560)]`, `[ADB]`, …).
---
--- As text (`--log-timestamp`, Appium 2): the local time, the session's first
--- eight hex digits when there is a session, the source with its instance. A
--- message over several lines repeats the time on each, without a tag:
---
---   2026-08-24 00:01:35.649 [HTTP] --> GET /status
---   2026-08-24 14:22:59.864 [52b2ea45][XCUITestDriver@cad5] Session created with session id: …
---   2026-08-24 14:24:15.782 ProxyRequestError: Request failed with status code 400
---   2026-08-24 14:24:15.782     at JWProxy.proxy (…)
---
--- Such a message arrives whole, as one raw entry; the steps below treat it like
--- the NDJSON lines it would have been.
---
--- Two steps make the file readable (`finish`):
--- 1. Lines that belong together become one entry: a pretty-printed JSON spread
---    over many lines (`Creating session with W3C capabilities: {` … `}`), an
---    indented list or a stack trace (`    at …`) under the line that opened it.
--- 2. One HTTP call becomes one entry, from `--> GET /source` to its
---    `<-- GET /source 200 135 ms`: the request body, the answer of the driver
---    (`Got response with status …`, a page source through the condenser) and
---    the log lines in between unfold under it.
---
--- JSON or XML at the end of a message becomes the entry's body (`embed`).

local embed = require("lib.lua.logview.embed")
local registry = require("lib.lua.logview.registry")
local time = require("lib.lua.time.parse")

local M = {}

M.id = "appium"
M.label = "Appium server"

--- Longest head text before it is cut (a body keeps the whole text).
M.MAX_TEXT = 400

--- Short tags of the usual sources (the kind column is five wide).
local KIND = {
  HTTP = "HTTP",
  ["WD Proxy"] = "PROXY",
  W3C = "W3C",
  BaseDriver = "BASE",
  AndroidDriver = "DRV",
  UiAutomator2 = "UIA2",
  XCUITest = "XCUI",
  ADB = "ADB",
  Appium = "APPM",
  AppiumDriver = "APPM",
  XCUITestDriver = "XCUI",
  AndroidUiautomator2Driver = "UIA2",
  ["Protocol Converter"] = "PROTO",
  Logcat = "LCAT",
  Instrumentation = "INSTR",
}

-- The text shape: a local time with milliseconds, then a tag in brackets. A
-- line with the time but no tag continues the message above it.
local STAMP = "^(%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d[.,]%d+) "
local TEXT_START = "^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d[.,]%d+ %["

-- Tags only Appium writes (`[HTTP] -->`, `[Appium]`, `[AppiumDriver@7314]`,
-- `[XCUITestDriver@cad5]`), looked for right after the time.
local TEXT_MARKS = { "^%[HTTP%] [<%-]", "^%[Appium%] ", "^%[AppiumDriver@", "^%[%x+%]%[%w+Driver@" }

---@param line string
---@return boolean
function M.is_start(line)
  return line:find("^%s*{") ~= nil or line:find(TEXT_START) ~= nil
end

--- Confidence of the text shape: most lines carry the time, and one of them a
--- tag only Appium writes.
---@param head string[]
---@return number
local function detect_text(head)
  local seen, dated, marked = 0, 0, false
  for _, line in ipairs(head) do
    if line ~= "" then
      seen = seen + 1
      local stamp = line:match(STAMP)
      if stamp then
        dated = dated + 1
        if not marked then
          local rest = line:sub(#stamp + 2)
          for _, mark in ipairs(TEXT_MARKS) do
            if rest:find(mark) then
              marked = true
              break
            end
          end
        end
      end
    end
  end
  if seen == 0 or dated / seen < 0.8 or not marked then
    return 0
  end
  return 0.95
end

---@param head string[]
---@return number
function M.detect(head)
  local text = detect_text(head)
  if text > 0 then
    return text
  end
  local seen, hits, tagged = 0, 0, 0
  for _, line in ipairs(head) do
    if line ~= "" then
      seen = seen + 1
      if
        M.is_start(line)
        and line:find('"message":', 1, true)
        and (line:find('"timestamp":', 1, true) or line:find('"level":', 1, true))
      then
        hits = hits + 1
        -- Appium's own mark: the message starts with a source tag (`[HTTP] `, `[debug] `).
        if line:find('"message":"[', 1, true) then
          tagged = tagged + 1
        end
      end
    end
  end
  if seen == 0 then
    return 0
  end
  local share = hits / seen
  if share < 0.5 then
    return 0
  end
  -- Any other Node.js log as NDJSON (winston) has the same fields but no source
  -- tags: it is read the same way, with less certainty that it is Appium.
  if share >= 0.8 and tagged / hits >= 0.5 then
    return 0.95
  end
  return 0.6
end

-- ── One line ─────────────────────────────────────────────────────────────

---@class Lib.Logview.AppiumLine
---@field rest string  the message without its prefixes
---@field source string|nil  `HTTP`, `WD Proxy`, `W3C`, …
---@field debug boolean  `[debug]` in front
---@field lines? string[]  text shape: the whole message, its first line `rest`
---@field srcs? integer[]  text shape: the original line of each of `lines`

--- What `parse` learnt about each entry, for `finish` (weak: gone with the doc).
---@type table<Lib.Logview.Entry, Lib.Logview.AppiumLine>
local meta = setmetatable({}, { __mode = "k" })

--- `[debug] [W3C (b6d81560)] Calling …` -> debug, `W3C`, `b6d81560`, `Calling …`.
---@param msg string
---@return boolean debug
---@return string|nil source
---@return string|nil instance
---@return string rest
local function split_prefix(msg)
  local debug = false
  local rest = msg
  if rest:sub(1, 8) == "[debug] " then
    debug = true
    rest = rest:sub(9)
  end
  local tag, after = rest:match("^%[([^%]]+)%] ?(.*)$")
  if not tag then
    return debug, nil, nil, rest
  end
  local name, instance = tag:match("^(.-) %((%w+)%)$")
  return debug, name or tag, instance, after
end

--- A text cut for a head row.
---@param text string
---@return string
local function cut(text)
  if #text > M.MAX_TEXT then
    return text:sub(1, M.MAX_TEXT) .. "…"
  end
  return text
end

--- `[52b2ea45][XCUITestDriver@cad5] …` -> session, source, instance, the rest.
---@param msg string
---@return string|nil session
---@return string|nil source
---@return string|nil instance
---@return string rest
local function split_text_prefix(msg)
  local session, after = msg:match("^%[(%x%x%x%x%x%x%x%x)%](%[.*)$")
  local rest = after or msg
  local tag, tail = rest:match("^%[([^%]]+)%] ?(.*)$")
  if not tag then
    return session, nil, nil, rest
  end
  local name, instance = tag:match("^(.-)@(%w+)$")
  return session, name or tag, instance, tail
end

--- One message of the text shape: the time, the tags, the lines that follow.
---@param raw Lib.Logview.RawEntry
---@param ctx? Lib.Logview.ParseCtx
---@return Lib.Logview.Entry
local function parse_text(raw, ctx)
  ---@type Lib.Logview.Entry
  local e = { src = raw.src, src_end = raw.src_end, kind = "", text = "" }
  local stamp = raw.head:match(STAMP)
  local ms, info = time.parse(stamp, { filename = ctx and ctx.filename })
  if ms then
    e.t_ms = ms
    e.offset_min = type(info) == "table" and info.zone and info.offset_min or nil
    e.time = time.format(ms, "time", e.offset_min)
  end
  local session, source, instance, rest = split_text_prefix(raw.head:sub(#stamp + 2))
  local lines, srcs = { rest }, { raw.src }
  for i, line in ipairs(raw.cont) do
    -- Each line of the message repeats the time: off with it, the indent stays.
    local own = line:match(STAMP)
    lines[#lines + 1] = own and line:sub(#own + 2) or line
    srcs[#srcs + 1] = raw.src + i
  end
  while #lines > 1 and lines[#lines]:find("^%s*$") do
    lines[#lines], srcs[#srcs] = nil, nil
  end
  e.level = rest:find("^Encountered internal error") and "error" or "info"
  e.source = source
  e.kind = source and (KIND[source] or source:sub(1, 5):upper()) or ""
  if session or instance then
    e.corr = { session = session, driver = instance }
  end
  e.text = rest
  meta[e] = { rest = rest, source = source, debug = false, lines = lines, srcs = srcs }
  return e
end

---@param raw Lib.Logview.RawEntry
---@param ctx? Lib.Logview.ParseCtx
---@return Lib.Logview.Entry
function M.parse(raw, ctx)
  if raw.head:find(TEXT_START) then
    return parse_text(raw, ctx)
  end
  ---@type Lib.Logview.Entry
  local e = { src = raw.src, src_end = raw.src_end, kind = "", text = "" }
  local obj, err = embed.decode(raw.head)
  if type(obj) ~= "table" or type(obj.message) ~= "string" then
    e.text = cut(raw.head)
    e.note = obj == nil and ("invalid JSON: " .. tostring(err)) or "no message"
    return e
  end

  if type(obj.timestamp) == "string" then
    local ms, info = time.parse(obj.timestamp, { filename = ctx and ctx.filename })
    if ms then
      e.t_ms = ms
      -- Shown as written: in the zone the timestamp carries.
      e.offset_min = type(info) == "table" and info.zone and info.offset_min or nil
      e.time = time.format(ms, "time", e.offset_min)
    end
  end

  local debug, source, instance, rest = split_prefix(obj.message)
  local level = registry.level_of(obj.level)
  if level ~= "error" and level ~= "fatal" and level ~= "warn" then
    level = debug and "debug" or "info"
  end
  if rest:find("^Encountered internal error") then
    level = "error"
  end
  e.level = level
  e.source = source
  e.kind = source and (KIND[source] or source:sub(1, 5):upper()) or ""
  if instance then
    e.corr = { driver = instance }
  end
  e.text = rest

  if #raw.cont > 0 then
    -- Not NDJSON: a line the server wrote outside the JSON stream (a crash).
    local srcs = {}
    for i = 1, #raw.cont do
      srcs[i] = raw.src + i
    end
    e.body =
      { { kind = "lines", label = "text", src = raw.src + 1, value = raw.cont, srcs = srcs } }
  end
  meta[e] = { rest = rest, source = source, debug = debug }
  return e
end

-- ── Lines that belong together ───────────────────────────────────────────

--- Opening minus closing brackets of a line, not counting those inside strings.
---@param text string
---@return integer
local function bracket_delta(text)
  local depth, in_str, i, n = 0, false, 1, #text
  while i <= n do
    local c = text:sub(i, i)
    if in_str then
      if c == "\\" then
        i = i + 1
      elseif c == '"' then
        in_str = false
      end
    elseif c == '"' then
      in_str = true
    elseif c == "{" or c == "[" then
      depth = depth + 1
    elseif c == "}" or c == "]" then
      depth = depth - 1
    end
    i = i + 1
  end
  return depth
end

---@class Lib.Logview.AppiumGroup
---@field e Lib.Logview.Entry  the first line's entry, grown into the group
---@field info Lib.Logview.AppiumLine
---@field lines string[]  the messages (without prefixes)
---@field srcs integer[]  their original lines
---@field depth integer  open brackets of a JSON spread over lines
---@field summary? string  the embedded JSON's summary
---@field part? Lib.Logview.Body  the embedded JSON or XML

--- Whether a line ends in `{` or `[` (trailing blanks aside): a JSON spread
--- over the following lines starts here. Scans from the end, no pattern over
--- the whole line (SEC-32).
---@param text string
---@return boolean
local function opens_block(text)
  local j = #text
  while j > 0 do
    local b = text:byte(j)
    if b ~= 32 and b ~= 9 then
      return b == 123 or b == 91
    end
    j = j - 1
  end
  return false
end

--- Whether a line continues the group above it.
---@param g Lib.Logview.AppiumGroup|nil
---@param info Lib.Logview.AppiumLine
---@return boolean
local function continues(g, info)
  -- A message of the text shape arrives whole: nothing to add to it, nothing it adds to.
  if not g or g.info.lines or info.lines then
    return false
  end
  if g.info.source ~= info.source or g.info.debug ~= info.debug then
    return false
  end
  if g.depth > 0 then
    return info.rest:find("^[%s%]}]") ~= nil
  end
  return info.rest:find("^%s%s") ~= nil
end

--- Body and summary of a group: JSON or XML at the end of its text, else the
--- continuation lines.
---@param g Lib.Logview.AppiumGroup
local function close_group(g)
  local e = g.e
  local text = table.concat(g.lines, "\n")
  local value, at = embed.find_json(text)
  if value ~= nil and at then
    local head = text:sub(1, at - 1):gsub("%s+$", "")
    local is_envelope = type(value) == "table" and value.sessionId ~= nil
    local inner = is_envelope and embed.unwrap(value) or value
    local summary, level = embed.response_text(inner)
    if not is_envelope and not embed.is_page_source(inner) then
      summary = embed.brief(value, 80)
    end
    g.summary = summary
    if level == "error" and e.level ~= "error" and e.level ~= "fatal" then
      e.level = "warn"
    end
    e.text = cut(head ~= "" and (head .. " " .. summary) or summary)
    if is_envelope and type(value.sessionId) == "string" then
      e.corr = e.corr or {}
      e.corr.sessionId = value.sessionId
    end
    g.part = embed.body_of(is_envelope and "response" or "json", inner, e.src)
  else
    local xml_at = embed.find_xml(text)
    if xml_at then
      -- No JSON that decodes but XML: Appium cut a long message (`…packa...`), so the
      -- envelope is broken and the XML still JSON-escaped. Show what is there.
      local xml = text:sub(xml_at)
      if xml:find('=\\"', 1, true) then
        xml = embed.unescape(xml)
      end
      local was_cut
      xml, was_cut = embed.close_xml(xml)
      g.summary = ("page source · %d nodes"):format(embed.count_nodes(xml))
      if was_cut then
        g.summary = g.summary .. " (cut off in the log)"
        e.note = "message cut off in the log: only its start is shown"
      end
      e.text = cut((text:sub(1, xml_at - 1):gsub("%s+$", "") .. " " .. g.summary))
      g.part = { kind = "pagesource", label = "page source", src = e.src, value = xml }
    else
      e.text = cut(g.lines[1])
      if #g.lines > 1 then
        local more, srcs = {}, {}
        for i = 2, #g.lines do
          more[#more + 1] = g.lines[i]
          srcs[#srcs + 1] = g.srcs[i]
        end
        g.part = {
          kind = "lines",
          label = ("%d more %s"):format(#more, #more == 1 and "line" or "lines"),
          src = g.srcs[2],
          value = more,
          srcs = srcs,
        }
      end
    end
  end
  if g.part then
    e.body = e.body or {}
    table.insert(e.body, 1, g.part)
  end
end

--- Step 1: lines that belong together -> groups.
---@param entries Lib.Logview.Entry[]
---@return Lib.Logview.Entry[] out
---@return table<Lib.Logview.Entry, Lib.Logview.AppiumGroup> group_of
local function group_lines(entries)
  local out, group_of = {}, {}
  local cur ---@type Lib.Logview.AppiumGroup|nil
  for _, e in ipairs(entries) do
    local info = meta[e]
    if not info then
      if cur then
        close_group(cur)
      end
      cur = nil
      out[#out + 1] = e
    elseif info.rest:find("^%s*$") and not (info.lines and #info.lines > 1) then
      -- `[HTTP] ` after every call, `[debug] [ADB] ` between outputs: a separator.
      if cur and cur.depth > 0 then
        cur.e.src_end = e.src_end
      end
    elseif continues(cur, info) then
      ---@cast cur Lib.Logview.AppiumGroup
      cur.lines[#cur.lines + 1] = info.rest
      cur.srcs[#cur.srcs + 1] = e.src
      cur.e.src_end = e.src_end
      if cur.depth > 0 then
        cur.depth = cur.depth + bracket_delta(info.rest)
      end
      if e.level == "error" or e.level == "fatal" then
        cur.e.level = e.level
      end
    else
      if cur then
        close_group(cur)
      end
      local depth = not info.lines and opens_block(info.rest) and bracket_delta(info.rest) or 0
      cur = {
        e = e,
        info = info,
        lines = info.lines or { info.rest },
        srcs = info.srcs or { e.src },
        depth = math.max(0, depth),
      }
      group_of[e] = cur
      out[#out + 1] = e
    end
  end
  if cur then
    close_group(cur)
  end
  return out, group_of
end

-- ── One HTTP call ────────────────────────────────────────────────────────

---@class Lib.Logview.AppiumCall
---@field e Lib.Logview.Entry  the `-->` line's entry, grown into the call
---@field method string
---@field path string
---@field status? integer
---@field ms? integer
---@field command? string
---@field request? Lib.Logview.Body
---@field request_seen boolean
---@field failure? string  `Encountered internal error running command: …`
---@field answered? boolean  Appium answered the client (`Responding to client …`)
---@field response? Lib.Logview.Body
---@field summary? string
---@field level? Lib.Logview.Level
---@field log string[]
---@field log_srcs integer[]

--- `/wd/hub/session/<id>/element/42/click` -> `/element/42/click` and the id.
---@param path string
---@return string short
---@return string|nil session
local function short_path(path)
  path = path:gsub("^/wd/hub", "")
  local sid, rest = path:match("^/session/([%w%-]+)(/.*)$")
  if sid then
    return rest, sid
  end
  sid = path:match("^/session/([%w%-]+)$")
  if sid then
    return "/session", sid
  end
  return path, nil
end

--- The finished entry of a call.
---@param c Lib.Logview.AppiumCall
---@return Lib.Logview.Entry
local function close_call(c)
  local e = c.e
  local short, sid = short_path(c.path)
  e.kind = "REQ"
  if sid then
    e.corr = e.corr or {}
    e.corr.sessionId = sid
  end
  local parts = { c.method .. " " .. short }
  if c.command then
    parts[#parts + 1] = " · " .. c.command
  end
  if c.status then
    parts[#parts + 1] = " → " .. c.status
    local summary = c.summary
    if c.status >= 400 and c.failure then
      summary = c.failure
    end
    if summary then
      parts[#parts + 1] = " · " .. summary
    end
    if c.ms then
      parts[#parts + 1] = (" (%d ms)"):format(c.ms)
      e.dur_ms = c.ms
    end
  else
    parts[#parts + 1] = " → no answer in the log"
  end
  e.text = cut(table.concat(parts))
  e.level = (c.status and c.status >= 400) and "error" or c.level or "info"

  local body = {}
  if c.request then
    c.request.label = "request"
    body[#body + 1] = c.request
  end
  if c.response then
    body[#body + 1] = c.response
  end
  if #c.log > 0 then
    body[#body + 1] = {
      kind = "lines",
      label = ("log · %d %s"):format(#c.log, #c.log == 1 and "line" or "lines"),
      src = c.log_srcs[1],
      value = c.log,
      srcs = c.log_srcs,
    }
  end
  e.body = #body > 0 and body or nil
  return e
end

--- A result Appium cut off in the log (no JSON left to decode), short: a
--- screenshot by its length, anything else by its start.
---@param text string|nil
---@return string|nil
local function raw_result(text)
  if not text then
    return nil
  end
  -- `\n` stays escaped in a cut string: backslashes belong to the run.
  local b64 = text:match('^"([%w+/=\\]+)')
  if b64 and #b64 >= embed.BASE64_MIN then
    return ("<base64, cut off after %d chars>"):format(#b64)
  end
  if #text > 80 then
    return text:sub(1, 80) .. "…"
  end
  return text
end

--- A body part as the answer of a call (labelled `response`).
---@param part Lib.Logview.Body|nil
---@return Lib.Logview.Body|nil
local function response_part(part)
  if not part then
    return nil
  end
  local copy = {}
  for k, v in pairs(part) do
    copy[k] = v
  end
  copy.label = part.kind == "pagesource" and "response · page source" or "response"
  return copy
end

--- One group inside a call: the request body, the answer, else a log line.
---@param c Lib.Logview.AppiumCall
---@param g Lib.Logview.AppiumGroup
local function absorb(c, g)
  local e, info = g.e, g.info
  c.e.src_end = math.max(c.e.src_end, e.src_end)
  if info.source == "HTTP" and not c.request_seen then
    c.request_seen = true
    if g.part then
      c.request = g.part
    end
    if g.part or info.rest:find("^{") then
      return
    end
  end
  -- The driver's answer (`Got response …`) stands for the call until Appium's own
  -- answer to the client (`Responding to client … result:`) is seen: that one wins.
  local status = info.rest:match("^Got response with status (%d+)")
  if status and not c.answered then
    c.response = response_part(g.part)
    c.summary = g.summary
  end
  local cmd = info.rest:match("to command name '([^']+)'")
    or info.rest:match("^Calling AppiumDriver%.([%w_]+)%(")
    or info.rest:match("^Responding to client with driver%.([%w_]+)%(")
  if cmd and not c.command then
    c.command = cmd
  end
  local result = info.rest:match("^Responding to client with driver%.[%w_]+%(%) result:")
  if result then
    c.answered = true
    c.response = response_part(g.part)
    c.summary = g.summary or raw_result(info.rest:match("result: (.*)$"))
  end
  if e.level == "error" or e.level == "fatal" then
    c.level = e.level
  end
  if e.note and not c.e.note then
    c.e.note = e.note
  end
  local failure = info.rest:match("^Encountered internal error running command:%s*(.*)$")
  -- The text shape puts the error on the next line.
  if failure == "" and g.lines[2] then
    failure = g.lines[2]:match("^%s*(.-)%s*$")
  end
  if failure and failure ~= "" and not c.failure then
    c.failure = failure
  end
  local tag = info.source and ("[" .. info.source .. "] ") or ""
  for i, line in ipairs(g.lines) do
    c.log[#c.log + 1] = (i == 1 and tag or string.rep(" ", #tag)) .. line
    c.log_srcs[#c.log_srcs + 1] = g.srcs[i]
  end
end

--- Lines that belong together become one entry, one HTTP call becomes one entry.
---@param entries Lib.Logview.Entry[]
---@return Lib.Logview.Entry[]
function M.finish(entries)
  local grouped, group_of = group_lines(entries)
  local out = {}
  local call ---@type Lib.Logview.AppiumCall|nil
  for _, e in ipairs(grouped) do
    local g = group_of[e]
    local http = g and g.info.source == "HTTP" and g.info.rest or nil
    local method, path = nil, nil
    if http then
      method, path = http:match("^%-%-> (%u+) (%S+)")
    end
    if method then
      if call then
        out[#out + 1] = close_call(call)
      end
      -- The text shape writes the request body on the `-->` line itself.
      local request = g and g.part or nil
      call = {
        e = e,
        method = method,
        path = path,
        request = request,
        request_seen = request ~= nil,
        log = {},
        log_srcs = {},
      }
      e.body = nil
    elseif call and http and http:find("^<%-%- %u+ %S+ %d+") then
      local status, ms = http:match("^<%-%- %u+ %S+ (%d+) (%d+) ms")
      if not status then
        status = http:match("^<%-%- %u+ %S+ (%d+)")
      end
      call.status = tonumber(status)
      call.ms = tonumber(ms)
      call.e.src_end = math.max(call.e.src_end, e.src_end)
      out[#out + 1] = close_call(call)
      call = nil
    elseif call and g then
      absorb(call, g)
    elseif call then
      -- A line that is no NDJSON (broken, or written outside the stream) inside a
      -- call stays in the call's log, in its place in time.
      call.log[#call.log + 1] = e.text
      call.log_srcs[#call.log_srcs + 1] = e.src
      call.e.src_end = math.max(call.e.src_end, e.src_end)
      if e.note and not call.e.note then
        call.e.note = e.note
      end
    else
      out[#out + 1] = e
    end
  end
  if call then
    out[#out + 1] = close_call(call)
  end
  return out
end

return M
