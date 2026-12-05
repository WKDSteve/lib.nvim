---@module 'lib.lua.logview.formats.browserstack'
--- BrowserStack App Automate logs: the device log (`*-logs-v2.txt.log`) and the
--- session log share one line shape (formats F1 and F2 of the log-view notes):
---
---   2026-10-29 7:59:21:516 REQUEST [2026-10-29 7:59:21:516] GET /session/<id>/source {}
---   2026-10-29 7:59:21:693 RESPONSE {"sessionId":"<id>","value":"<?xml …"}
---   2026-9-23 13:30:17:638 SESSION_SETUP_TIME {"downloading_app":19528,…}
---   2026-10-29 7:58:38:736 START_SESSION
---   2026-10-29 8:1:1:262 STOP_SESSION {"status":1,"sessionId":"…","value":{"message":"…"}}
---
--- Date and time come without leading zeros and the milliseconds follow a colon
--- (`:20` means 20 ms). A RESPONSE right after a REQUEST is its answer: the two
--- become one entry (`finish`), which halves the rows and puts the answer next
--- to the call that caused it.

local embed = require("lib.lua.logview.embed")
local lvjson = require("lib.lua.logview.json")
local time = require("lib.lua.time.parse")
local decode, brief = embed.decode, embed.brief
local response_text, body_of = embed.response_text, embed.body_of

local M = {}

M.id = "browserstack"
M.label = "BrowserStack"

-- Anchored, no backtracking: the date, the time, then an upper-case tag.
local START = "^(%d%d%d%d)%-(%d%d?)%-(%d%d?) (%d%d?):(%d%d?):(%d%d?):(%d+) ([%u_]+)"

---@param line string
---@return boolean
function M.is_start(line)
  return line:find(START) ~= nil
end

---@param head string[]
---@return number
function M.detect(head)
  local seen, hits = 0, 0
  for _, line in ipairs(head) do
    if line ~= "" then
      seen = seen + 1
      if M.is_start(line) then
        hits = hits + 1
      end
    end
  end
  if seen == 0 then
    return 0
  end
  return hits / seen >= 0.5 and 0.9 or 0
end

-- ── Parsing ──────────────────────────────────────────────────────────────

local KIND = {
  REQUEST = "REQ",
  RESPONSE = "RESP",
  SESSION_SETUP_TIME = "SETUP",
  START_SESSION = "START",
  STOP_SESSION = "STOP",
}

--- `/session/<id>/element/42/click` -> `/element/42/click`, the id goes to `corr`.
---@param path string
---@return string short
---@return string|nil session
local function short_path(path)
  local sid, rest = path:match("^/session/([%w%-]+)(/.*)$")
  if sid then
    return rest, sid
  end
  return path, nil
end

--- `{"downloading_app":19528,…}` -> `downloading_app 19.5 s, …` (milliseconds).
---@param value table
---@return string
local function setup_text(value)
  local keys = {}
  for k in pairs(value) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    local v = value[k]
    if type(v) == "number" then
      parts[#parts + 1] = v >= 1000 and ("%s %.1f s"):format(k, v / 1000)
        or ("%s %d ms"):format(k, math.floor(v + 0.5))
    end
  end
  return "setup: " .. table.concat(parts, ", ")
end

---@param raw Lib.Logview.RawEntry
---@return Lib.Logview.Entry
function M.parse(raw)
  local y, mo, d, h, mi, s, ms, tag = raw.head:match(START)
  ---@type Lib.Logview.Entry
  local e = { src = raw.src, src_end = raw.src_end, kind = KIND[tag] or tag, text = "" }
  -- `START` matched (only starts reach `parse`), so every capture is a run of digits.
  local n = function(v)
    return tonumber(v) --[[@as integer]]
  end
  local yy, mm, dd, hh, mn, ss, mss = n(y), n(mo), n(d), n(h), n(mi), n(s), n(ms)
  -- The device log writes no zone: the time is taken as written (`offset_min` stays nil).
  e.t_ms = time.civil_ms(yy, mm, dd, hh, mn, ss, mss)
  e.time = ("%02d:%02d:%02d.%03d"):format(hh, mn, ss, mss)

  local _, stop = raw.head:find(START)
  local rest = raw.head:sub(stop + 1):gsub("^%s+", "")
  if #raw.cont > 0 then
    rest = rest .. "\n" .. table.concat(raw.cont, "\n")
  end

  if tag == "REQUEST" then
    -- `[2026-10-29 7:59:21:516] GET /session/<id>/source {}`
    local after = rest:gsub("^%b[]%s*", "")
    local method, path, json = after:match("^(%u+)%s+(%S+)%s*(.*)$")
    if method then
      local short, sid = short_path(path)
      e.text = method .. " " .. short
      if sid then
        e.corr = { sessionId = sid }
      end
      if json ~= "" and json ~= "{}" then
        local value, err = decode(json)
        if value == nil then
          e.note = "invalid JSON: " .. err
          e.body = { { kind = "lines", label = "request (raw)", src = raw.src, value = { json } } }
        else
          e.body = { body_of("request", value, raw.src) }
        end
      end
    else
      e.text = after
    end
    return e
  end

  if tag == "START_SESSION" then
    e.text = "session started"
    return e
  end

  local value, err
  if rest ~= "" then
    value, err = decode(rest)
  end
  if rest ~= "" and value == nil then
    e.text = rest:sub(1, 120):gsub("[\r\n]+", " ")
    e.note = "invalid JSON: " .. err
    e.body = { { kind = "lines", label = "raw", src = raw.src, value = { rest } } }
    return e
  end

  if type(value) == "table" and type(value.sessionId) == "string" then
    e.corr = { sessionId = value.sessionId }
  end

  if tag == "RESPONSE" then
    -- The answer is `value` of the envelope; a bare JSON value (no envelope) is its own answer.
    local inner = value
    if type(value) == "table" and not lvjson.is_list(value) then
      inner = value.value
      if inner == nil then
        inner = lvjson.null()
      end
    end
    e.text, e.level = response_text(inner)
    local part = body_of("response", inner, raw.src)
    e.body = part and { part } or nil
  elseif tag == "SESSION_SETUP_TIME" and type(value) == "table" then
    e.text = setup_text(value)
  elseif tag == "STOP_SESSION" and type(value) == "table" then
    local msg = type(value.value) == "table" and value.value.message or nil
    e.text = "session stopped" .. (type(msg) == "string" and (": " .. msg) or "")
    if value.status ~= nil and value.status ~= 0 then
      e.level = "warn"
    end
    local part = body_of("stop", value, raw.src)
    e.body = part and { part } or nil
  else
    e.text = brief(value, 120)
    local part = body_of(tag:lower(), value, raw.src)
    e.body = part and { part } or nil
  end
  return e
end

--- A REQUEST followed directly by its RESPONSE becomes one entry:
--- `GET /source → page source · 214 nodes (177 ms)`.
---@param entries Lib.Logview.Entry[]
---@return Lib.Logview.Entry[]
function M.finish(entries)
  local out = {}
  local i = 1
  while i <= #entries do
    local e, nxt = entries[i], entries[i + 1]
    if e.kind == "REQ" and nxt and nxt.kind == "RESP" then
      local took = (nxt.t_ms and e.t_ms) and (nxt.t_ms - e.t_ms) or nil
      e.text = ("%s → %s%s"):format(e.text, nxt.text, took and (" (%d ms)"):format(took) or "")
      e.dur_ms = took
      e.level = nxt.level or e.level
      e.note = e.note or nxt.note
      e.src_end = nxt.src_end
      e.resp_src = nxt.src
      e.corr = e.corr or nxt.corr
      local body = {}
      for _, b in ipairs(e.body or {}) do
        body[#body + 1] = b
      end
      for _, b in ipairs(nxt.body or {}) do
        body[#body + 1] = b
      end
      e.body = #body > 0 and body or nil
      out[#out + 1] = e
      i = i + 2
    else
      out[#out + 1] = e
      i = i + 1
    end
  end
  return out
end

return M
