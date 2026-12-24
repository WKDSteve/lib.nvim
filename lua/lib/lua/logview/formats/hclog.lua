---@module 'lib.lua.logview.formats.hclog'
--- HashiCorp's hclog text, as Consul writes it next to the Tosca Server gateway
--- (`Logs/GatewayService/consul-<n>.log`): an ISO time with its zone, the level in
--- brackets padded to five, the module, the message (often `key=value` pairs).
---
---   2024-05-06T19:27:53.748Z [WARN]  agent: BootstrapExpect is set to 1
---   2024-05-06T19:27:53.829Z [INFO]  agent.server.raft: initial configuration: index=1
---   2024-05-06T19:27:54.000+0200 [ERROR] agent.anti_entropy: failed to sync: error="No cluster leader"
---
--- The module becomes the source, so one module's lines can be shown alone.

local registry = require("lib.lua.logview.registry")
local shared = require("lib.lua.logview.formats.shared")

local M = {}

M.id = "hclog"
M.label = "hclog (Consul)"
M.has_levels = true

-- Anchored: ISO date-time with an optional fraction and a zone (`Z`, `+0200`,
-- `+02:00`), the level in brackets, blanks.
local START = "^(%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d[.,]?%d*[Z+%-][%d:]*) %[(%u+)%] +"

-- The module in front of the message: `agent.server.raft: `.
local MODULE = "^([%w_%-]+[%w._%-]*): "

---@param line string
---@return boolean
function M.is_start(line)
  local _, _, stamp, lvl = line:find(START)
  -- hclog writes milliseconds (JSON: microseconds); nine digits are Docker's
  -- `--timestamps` in front of a message that opens with `[ERROR]`.
  if stamp and stamp:find("[.,]%d%d%d%d%d%d%d") then
    return false
  end
  return lvl ~= nil and registry.level_of(lvl) ~= nil
end

---@param head string[]
---@param filename string
---@return number
function M.detect(head, filename)
  local score = shared.detect(head, M.is_start, 0.85)
  if score > 0 and type(filename) == "string" and filename:find("^consul") then
    return 0.95
  end
  return score
end

---@param raw Lib.Logview.RawEntry
---@param ctx? Lib.Logview.ParseCtx
---@return Lib.Logview.Entry
function M.parse(raw, ctx)
  local _, stop, stamp, lvl = raw.head:find(START)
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
  local message = raw.head:sub(stop + 1)
  local _, mstop, module = message:find(MODULE)
  if mstop then
    e.source = module
    message = message:sub(mstop + 1)
  end
  e.text = shared.strip(message)
  e.body = shared.body(e.text, shared.trim_cont(raw.cont), raw.src)
  return e
end

return M
