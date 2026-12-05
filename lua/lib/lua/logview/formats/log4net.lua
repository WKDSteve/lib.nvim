---@module 'lib.lua.logview.formats.log4net'
--- log4net's usual text layout (`%date [%thread] %-5level %logger - %message`),
--- as the Tosca Distribution Agent writes `ToscaDistributionAgent.log`: a local
--- time with a decimal comma, the thread in brackets, the level padded to five,
--- the logger, ` - `, the message. An exception follows on its own lines.
---
---   2026-09-28 06:44:27,639 [11] WARN  Tricentis.Demo.SyncService - Trying to reconnect...
---   2026-09-28 06:44:29,707 [6] ERROR Tricentis.Demo.Program - Error in background task
---   System.ServiceModel.CommunicationException: No connection could be made …
---    ---> System.Net.Http.HttpRequestException: …
---      at System.Net.Sockets.Socket.Connect()
---
--- The logger's last part becomes the source; thread and the whole logger go to
--- the correlation ids.

local registry = require("lib.lua.logview.registry")
local shared = require("lib.lua.logview.formats.shared")

local M = {}

M.id = "log4net"
M.label = "log4net text (Tosca Distribution Agent)"
M.has_levels = true

-- Anchored: date, time with a comma fraction, `[thread]`, the level, the logger, ` - `.
local START = "^(%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d,%d+) %[([^%]]*)%] (%u+) +(%S+) %- ?"

---@param line string
---@return boolean
function M.is_start(line)
  local _, _, _, _, lvl = line:find(START)
  return lvl ~= nil and registry.level_of(lvl) ~= nil
end

---@param head string[]
---@param filename string
---@return number
function M.detect(head, filename)
  local score = shared.detect(head, M.is_start, 0.85)
  if score > 0 and type(filename) == "string" and filename:find("^ToscaDistributionAgent") then
    return 0.95
  end
  return score
end

---@param raw Lib.Logview.RawEntry
---@param ctx? Lib.Logview.ParseCtx
---@return Lib.Logview.Entry
function M.parse(raw, ctx)
  local _, stop, stamp, thread, lvl, logger = raw.head:find(START)
  local level = registry.level_of(lvl)
  ---@type Lib.Logview.Entry
  local e = {
    src = raw.src,
    src_end = raw.src_end,
    kind = level and shared.KIND[level] or lvl:sub(1, 3),
    level = level,
    text = "",
  }
  shared.time(e, stamp, ctx)
  e.source = logger:match("([^.]+)$") or logger
  e.corr = { thread = thread, logger = logger }
  e.text = shared.strip(raw.head:sub(stop + 1))
  e.body = shared.body(e.text, shared.trim_cont(raw.cont), raw.src)
  return e
end

return M
