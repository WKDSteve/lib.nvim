---@module 'lib.lua.logview.formats.serilog_text'
--- Tosca Server services writing Serilog's text output (format F5 of the
--- log-view notes): Gateway, Authentication, Project, Notification, Rdp and the
--- other services. Template `{Timestamp:yyyy-MM-dd HH:mm:ss.fff zzz} [{Level:u3}]
--- {Message}{NewLine}{Exception}`:
---
---   2026-09-20 09:19:51.215 +00:00 [WRN] RequestId: 0HABC:00000001, PreviousRequestId: -
---   ResponderMiddleware found 1 error ->
---   2026-06-24 17:04:33.299 +00:00 [ERR] #5f3a…::Unhandled exception! System.X: …
---    ---> System.Net.Http.HttpRequestException: …
---      at System.Net.Http.HttpConnectionPool.ConnectAsync(…)
---
--- The offset is part of the time (`+05:30` too), so `t_ms` is UTC. A message that
--- is only the request ids (the Gateway's Ocelot middleware) shows its next line
--- as text and keeps the ids as correlation; a `#<hex>::` prefix (the services'
--- exception id) moves to the correlation too.

local shared = require("lib.lua.logview.formats.shared")

local M = {}

M.id = "serilog_text"
M.label = "Serilog text (Tosca Server)"
M.has_levels = true

-- Anchored: date, time with a fraction, an optional offset, `[LVL]`.
local START =
  "^(%d%d%d%d%-%d%d%-%d%d[ T]%d%d:%d%d:%d%d[.,]?%d*)( ?[+-]?%d?%d?:?%d?%d?) %[(%u%u%u)%] ?"

local LEVELS = {
  VRB = "trace",
  DBG = "debug",
  INF = "info",
  WRN = "warn",
  ERR = "error",
  FTL = "fatal",
}

---@param line string
---@return boolean
function M.is_start(line)
  local _, _, _, _, lvl = line:find(START)
  return lvl ~= nil and LEVELS[lvl] ~= nil
end

---@param head string[]
---@return number
function M.detect(head)
  return shared.detect(head, M.is_start, 0.9)
end

---@param raw Lib.Logview.RawEntry
---@param ctx? Lib.Logview.ParseCtx
---@return Lib.Logview.Entry
function M.parse(raw, ctx)
  local _, stop, stamp, zone, lvl = raw.head:find(START)
  ---@type Lib.Logview.Entry
  local e = { src = raw.src, src_end = raw.src_end, kind = lvl, level = LEVELS[lvl], text = "" }
  shared.time(e, stamp .. zone, ctx)

  local message = raw.head:sub(stop + 1)
  local corr = {}
  -- `#e28249d9…::Unhandled exception` -> id in `corr`, message without it.
  local id, after = message:match("^#(%x+)::()")
  if id then
    corr.id = id
    message = message:sub(after --[[@as integer]])
  end

  local cont = shared.trim_cont(raw.cont)
  local message_src = raw.src
  local rid, prev = message:match("^RequestId: ([^,%s]+), PreviousRequestId: (%S+)%s*$")
  if rid then
    corr.RequestId = rid
    if prev ~= "-" then
      corr.PreviousRequestId = prev
    end
    -- The message proper is the next line; the ids alone say nothing on a row.
    if #cont > 0 then
      message = cont[1]
      local rest = {}
      for i = 2, #cont do
        rest[i - 1] = cont[i]
      end
      cont = rest
      message_src = raw.src + 1
    end
  end
  if next(corr) then
    e.corr = corr
  end
  e.text = message
  e.dir = shared.dir(message)
  e.body = shared.body(message, cont, message_src)
  return e
end

return M
