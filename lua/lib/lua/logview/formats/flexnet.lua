---@module 'lib.lua.logview.formats.flexnet'
--- The FlexNet license server, `flexnetls.<date>.<n>.log` (format F9 of the
--- log-view notes): an ISO time with a decimal comma and `Z`, the level padded to
--- five, ` - `, the client in brackets (a hash, often with a user name glued on).
---
---   2026-10-07T03:25:07,117Z WARN  - [0A1B…F9demo.user] Unable to handle request for feature X 10.1
---   2026-10-07T04:02:43,271Z INFO  - Server started
---
--- The client moves to the correlation ids, so one refusal per client folds into
--- a run of repeats (`collapse`) and `*` finds a client across the file.

local registry = require("lib.lua.logview.registry")
local shared = require("lib.lua.logview.formats.shared")

local M = {}

M.id = "flexnet"
M.label = "FlexNet license server"
M.has_levels = true

-- Anchored: ISO date-time with a comma fraction and `Z`, an upper-case level, ` - `.
local START = "^(%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d[.,]%d+Z) (%u+) +%- ?"

---@param line string
---@return boolean
function M.is_start(line)
  local _, _, _, lvl = line:find(START)
  return lvl ~= nil and registry.level_of(lvl) ~= nil
end

---@param head string[]
---@param filename string
---@return number
function M.detect(head, filename)
  local score = shared.detect(head, M.is_start, 0.85)
  if score > 0 and type(filename) == "string" and filename:find("^flexnetls") then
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
  shared.clock(e, stamp, ctx)
  local message = raw.head:sub(stop + 1)
  if message:sub(1, 1) == "[" then
    local close = message:find("]", 2, true)
    if close then
      e.corr = { client = message:sub(2, close - 1) }
      message = message:sub(close + 1)
    end
  end
  e.text = shared.strip(message)
  e.body = shared.body(e.text, shared.trim_cont(raw.cont), raw.src)
  return e
end

return M
