---@module 'lib.lua.logview.formats.serilog_json'
--- Tosca Server services writing Serilog JSON, one event per line (format F6 of
--- the log-view notes). Serilog's `JsonFormatter` and the compact CLEF form:
---
---   {"Timestamp":"2026-10-06T06:16:06.857+00:00","Level":"Warning",
---    "MessageTemplate":"Request starting {Method} {Path}","Properties":{"Method":"GET",…}}
---   {"@t":"2026-10-06T06:16:06.857Z","@mt":"…{Path}…","@l":"Warning","Path":"/x",…}
---
--- The row shows the template filled with the properties (`embed.fill`);
--- the body holds the exception as a stack tree and the properties as JSON.
--- A line that is not valid JSON stays a row with a note.

local embed = require("lib.lua.logview.embed")
local json = require("lib.lua.logview.json")
local shared = require("lib.lua.logview.formats.shared")
local stack = require("lib.lua.logview.stack")

local M = {}

M.id = "serilog_json"
M.label = "Serilog JSON (Tosca Server)"
M.has_levels = true

local LEVELS = {
  Verbose = { "trace", "VRB" },
  Debug = { "debug", "DBG" },
  Information = { "info", "INF" },
  Warning = { "warn", "WRN" },
  Error = { "error", "ERR" },
  Fatal = { "fatal", "FTL" },
}

--- Envelope keys of CLEF: everything else at the top level is a property.
local CLEF = {}
for _, k in ipairs({ "@t", "@mt", "@m", "@l", "@x", "@i", "@r", "@tr", "@sp" }) do
  CLEF[k] = true
end

---@param line string
---@return boolean
function M.is_start(line)
  return line:sub(1, 1) == "{"
end

---@param head string[]
---@return number
function M.detect(head)
  local seen, hits = 0, 0
  for _, line in ipairs(head) do
    if line:find("%S") then
      seen = seen + 1
      -- The envelope's first keys; looked at in the first 200 bytes only.
      local start = line:sub(1, 200)
      if
        start:sub(1, 1) == "{"
        and (start:find('"Timestamp":"', 1, true) or start:find('"@t":"', 1, true))
      then
        hits = hits + 1
      end
    end
  end
  if seen == 0 then
    return 0
  end
  return hits / seen >= 0.5 and 0.9 or 0
end

---@param raw Lib.Logview.RawEntry
---@param ctx? Lib.Logview.ParseCtx
---@return Lib.Logview.Entry
function M.parse(raw, ctx)
  ---@type Lib.Logview.Entry
  local e = { src = raw.src, src_end = raw.src_end, kind = "", text = "" }
  local text = raw.head
  if #raw.cont > 0 then
    text = text .. "\n" .. table.concat(raw.cont, "\n")
  end
  local ok, ev = json.decode(text)
  if not ok or type(ev) ~= "table" then
    e.text = raw.head:sub(1, 200)
    e.note = "invalid JSON: " .. tostring(ev):gsub("^.-:%d+: ", "")
    return e
  end

  local clef = ev["@t"] ~= nil
  local props
  if clef then
    props = {}
    for k, v in pairs(ev) do
      if not CLEF[k] then
        props[k] = v
      end
    end
  else
    props = type(ev.Properties) == "table" and ev.Properties or {}
  end

  local stamp = clef and ev["@t"] or ev.Timestamp
  if type(stamp) == "string" then
    shared.time(e, stamp, ctx)
  end

  -- CLEF leaves the level out for Information.
  local level = clef and (ev["@l"] or "Information") or ev.Level
  local lv = LEVELS[level] or { nil, tostring(level or ""):sub(1, 3):upper() }
  e.level, e.kind = lv[1], lv[2]

  local rendered = clef and ev["@m"] or ev.RenderedMessage
  local template = clef and ev["@mt"] or ev.MessageTemplate
  if type(rendered) == "string" then
    e.text = rendered
  else
    e.text = embed.fill(type(template) == "string" and template or "", props)
  end
  if type(props.SourceContext) == "string" then
    e.source = props.SourceContext
  end

  local corr = {}
  for _, k in ipairs({ "RequestId", "TraceId", "ConnectionId" }) do
    local v = props[k] or ev[k] or (k == "TraceId" and ev["@tr"]) or nil
    if type(v) == "string" and v ~= "" then
      corr[k] = v
    end
  end
  if next(corr) then
    e.corr = corr
  end
  e.dir = shared.dir(e.text)

  -- The message may span lines (a SQL command): its first line is the row.
  local nl = e.text:find("\n", 1, true)
  local message_lines = {}
  if nl then
    message_lines = json.lines(e.text:sub(nl + 1))
    e.text = e.text:sub(1, nl - 1)
  end

  local parts = {}
  local exc = clef and ev["@x"] or ev.Exception
  if type(exc) == "string" and exc ~= "" then
    local lines = json.lines((exc:gsub("\r", "")))
    if stack.has_stack(lines) then
      local c = stack.count(lines)
      parts[#parts + 1] = {
        kind = "stack",
        label = ("exception · %d frames%s"):format(
          c.frames,
          c.inner > 0 and (" · %d inner"):format(c.inner) or ""
        ),
        src = raw.src,
        -- One JSON line holds the whole trace: every row points at it.
        value = { lines = lines, one_line = true },
      }
    else
      parts[#parts + 1] = { kind = "lines", label = "exception", src = raw.src, value = lines }
    end
  end
  if #message_lines > 0 then
    parts[#parts + 1] = {
      kind = "lines",
      label = ("message · %d more lines"):format(#message_lines),
      src = raw.src,
      value = message_lines,
    }
  end
  local payload = embed.payload(e.text, raw.src)
  if payload then
    parts[#parts + 1] = payload
  end
  if next(props) then
    parts[#parts + 1] = { kind = "json", label = "properties", src = raw.src, value = props }
  end
  e.body = #parts > 0 and parts or nil
  return e
end

return M
