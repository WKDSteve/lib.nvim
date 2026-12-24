---@module 'lib.lua.logview.formats.docker'
--- Container logs with timestamps: `docker logs --timestamps` and
--- `docker compose logs --timestamps`, with or without colours.
---
---   2026-05-06T19:27:53.748123456Z Server listening on :8080
---   web-1  | 2026-05-06T19:27:54.000000000Z ERROR: connection refused
---   web-1  | 2026-05-06T19:27:54.000000001Z     at connect (db.js:12)
---
--- The compose service becomes the source. A line whose message begins with a
--- blank continues the entry before it (a stack trace). Docker writes no level:
--- one is taken from the message only where it says it plainly.
---
--- Pure, as the rest of the reading copy.

local registry = require("lib.lua.logview.registry")
local shared = require("lib.lua.logview.formats.shared")

local M = {}

M.id = "docker"
M.label = "container log (docker)"
M.has_levels = true

local STAMP = "^(%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d%.?%d*[Z+%-][%d:]*)"
-- `<service>  | `: the name compose puts in front of every line
local PREFIX = "^([%w][%w_%.%-]*) +| ?"

--- `s` without terminal escape sequences (colours, cursor moves, window titles).
---@param s string
---@return string
function M.strip_ansi(s)
  if not s:find("\27", 1, true) then
    return s
  end
  return (s:gsub("\27%][^\7\27]*\7", ""):gsub("\27%[[0-9:;<=>?]*[ -/]*[@-~]", ""))
end

--- The compose prefix of a line: the service and the line without it; a line
--- without one comes back as it is, with a nil service.
---@param line string
---@return string|nil service
---@return string rest
function M.compose_prefix(line)
  local _, stop, service = line:find(PREFIX)
  if not stop then
    return nil, line
  end
  return service, line:sub(stop + 1)
end

--- One line taken apart: colours and prefix off, then the time and the message.
---@param line string
---@return string|nil stamp
---@return string message
---@return string|nil service
local function split(line)
  local service, rest = M.compose_prefix(M.strip_ansi(line))
  local _, stop, stamp = rest:find(STAMP)
  if not stop or (stop < #rest and rest:sub(stop + 1, stop + 1) ~= " ") then
    return nil, rest, service
  end
  return stamp, rest:sub(stop + 2), service
end

---@param line string
---@return boolean
function M.is_start(line)
  local stamp, message = split(line)
  return stamp ~= nil and not message:find("^[ \t]")
end

---@param head string[]
---@return number
function M.detect(head)
  local seen, hits = 0, 0
  for _, line in ipairs(head) do
    if line:find("%S") then
      seen = seen + 1
      if split(line) then
        hits = hits + 1
      end
    end
  end
  -- below every format that reads more of a line (hclog starts the same way)
  return (hits > 0 and hits / seen >= 0.5) and 0.6 or 0
end

--- The level a message states itself: `ERROR ...`, `[WARN] ...`, `level=info`.
---@param message string
---@return Lib.Logview.Level|nil
local function level_of(message)
  local word = message:match("^%[(%a+)%]")
    or message:match("^(%u%u%u+)[: ]")
    or message:match("^(%u%u%u+)$")
    or message:match('%f[%w]level="?(%a+)')
  return word and registry.level_of(word) or nil
end

---@param raw Lib.Logview.RawEntry
---@param ctx? Lib.Logview.ParseCtx
---@return Lib.Logview.Entry
function M.parse(raw, ctx)
  local stamp, message, service = split(raw.head)
  local level = level_of(message)
  ---@type Lib.Logview.Entry
  local e = {
    src = raw.src,
    src_end = raw.src_end,
    kind = level and shared.KIND[level] or "",
    level = level,
    source = service,
    text = shared.strip(message),
  }
  if stamp then
    shared.time(e, stamp, ctx)
  end
  local cont = {}
  for i, line in ipairs(raw.cont) do
    local _, m = split(line)
    cont[i] = m
  end
  e.body = shared.body(e.text, shared.trim_cont(cont), raw.src)
  return e
end

return M
