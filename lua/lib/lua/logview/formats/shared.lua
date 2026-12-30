---@module 'lib.lua.logview.formats.shared'
--- Pieces the line formats of the Tosca server and TBox logs share: detection by
--- the share of start lines, the time of a head, and the body of a multi-line
--- entry (a stack trace as a tree, other lines as they are, a payload at the end
--- of the message decoded).

local embed = require("lib.lua.logview.embed")
local stack = require("lib.lua.logview.stack")
local time = require("lib.lua.time.parse")

local M = {}

--- Confidence that `head` is written in a format: most lines that start with a
--- date must be its starts. Continuation lines (stack frames, wrapped text) do
--- not count against it, so a head of one error with a 19-line trace still says yes.
---@param head string[]
---@param is_start fun(line: string): boolean
---@param score number  the confidence on a match
---@return number
function M.detect(head, is_start, score)
  local dated, hits = 0, 0
  for _, line in ipairs(head) do
    if line:find("^%d%d%d%d%-%d") then
      dated = dated + 1
      if is_start(line) then
        hits = hits + 1
      end
    end
  end
  if hits == 0 then
    return 0
  end
  return hits / dated >= 0.5 and score or 0
end

--- The zone the text of a time writes, on its entry. Only a written zone counts:
--- without one the time is taken as written.
---@param e Lib.Logview.Entry
---@param info Lib.Time.ParseInfo|string  `time.parse`'s second result
function M.zone(e, info)
  if type(info) ~= "table" or not info.zone then
    return
  end
  e.offset_min = info.offset_min
  e.zulu = info.zone == "Z" or nil
end

--- Set `t_ms` and `time` of an entry from its timestamp text.
---@param e Lib.Logview.Entry
---@param stamp string  `2026-10-23 09:59:43,122`, `2026-09-20 09:19:51.215 +00:00`, ISO
---@param ctx? { filename?: string }
function M.time(e, stamp, ctx)
  local ms, info = time.parse(stamp, { filename = ctx and ctx.filename })
  if ms then
    e.t_ms = ms
    if type(info) == "table" then
      M.date_info(e, ms, info)
    end
    M.zone(e, info)
  end
  local clock = stamp:match("[T ](%d%d?:%d%d:%d%d)")
  local frac = stamp:match("%d%d:%d%d[.,](%d+)")
  if clock then
    e.time = clock .. (frac and ("." .. (frac .. "00"):sub(1, 3)) or "")
  end
end

--- Whether the time has a date (`e.dated`); without one the clock is kept as
--- `e.clock_ms` (milliseconds since midnight), which `:Case log merge` puts on a
--- day (`merge`).
---@param e Lib.Logview.Entry
---@param ms integer  `time.parse`'s result
---@param info Lib.Time.ParseInfo
function M.date_info(e, ms, info)
  e.dated = info.has_date == true
  if not info.has_date then
    e.clock_ms = ms
  end
end

--- The reading copy's level -> the three letters of the kind column.
---@type table<Lib.Logview.Level, string>
M.KIND = { trace = "TRC", debug = "DBG", info = "INF", warn = "WRN", error = "ERR", fatal = "FTL" }

--- Set `time` (the clock as written) and, when the stamp has a date (its own or
--- the file name's), `t_ms` and `offset_min`. A clock without any date gets no
--- `t_ms`: milliseconds since midnight would sort wrongly against dated logs.
---@param e Lib.Logview.Entry
---@param stamp string  any notation `lib.lua.time.parse` reads
---@param ctx? { filename?: string }
function M.clock(e, stamp, ctx)
  local ms, info = time.parse(stamp, { filename = ctx and ctx.filename })
  if not ms or type(info) ~= "table" then
    return
  end
  e.time = time.format(ms, "time", info.offset_min or 0)
  M.date_info(e, ms, info)
  if info.has_date then
    e.t_ms = ms
    M.zone(e, info)
  end
end

--- `s` without trailing blanks (linear).
---@param s string
---@return string
function M.rstrip(s)
  local n = #s
  while n > 0 and s:byte(n) <= 32 do
    n = n - 1
  end
  return n == #s and s or s:sub(1, n)
end

--- `s` without blanks at either end (linear).
---@param s string
---@return string
function M.strip(s)
  local a = s:find("%S")
  if not a then
    return ""
  end
  return M.rstrip(s:sub(a))
end

--- Share of the non-empty head lines that start an entry, given that the first
--- of them does: the formats whose entries span several lines (F7, F10) still
--- reach it when a stack trace or a message line follows every start.
---@param head string[]
---@param is_start fun(line: string): boolean
---@param min_share number
---@param score number
---@return number
function M.detect_first(head, is_start, min_share, score)
  local seen, hits, first = 0, 0, nil
  for _, line in ipairs(head) do
    if line:find("%S") then
      seen = seen + 1
      local hit = is_start(line)
      if first == nil then
        first = hit
      end
      if hit then
        hits = hits + 1
      end
    end
  end
  if not first or hits / seen < min_share then
    return 0
  end
  return score
end

--- Continuation lines without the blank ones at the end (TBox closes an entry
--- with a line holding one space).
---@param cont string[]
---@return string[]
function M.trim_cont(cont)
  local n = #cont
  while n > 0 and not cont[n]:find("%S") do
    n = n - 1
  end
  if n == #cont then
    return cont
  end
  local out = {}
  for i = 1, n do
    out[i] = cont[i]
  end
  return out
end

--- The body of an entry: the stack trace (message plus continuation) as one
--- `stack` part, or the continuation lines as a `lines` part, and a JSON/XML
--- payload at the end of the message.
---@param message string  the head's message
---@param cont string[]  continuation lines (trimmed)
---@param src integer  original line of the head
---@param cont_src? integer[]  original line of each continuation line, when they are not the lines after the head
---@return Lib.Logview.Body[]|nil
function M.body(message, cont, src, cont_src)
  local parts = {}
  if #cont > 0 then
    -- Ascending, so lines in one run end at `src + #cont`.
    local srcs
    if cont_src and cont_src[#cont] ~= src + #cont then
      srcs = {}
      for i = 1, #cont do
        srcs[i] = cont_src[i]
      end
    end
    if stack.has_stack(cont) then
      local lines = { message }
      for i, l in ipairs(cont) do
        lines[i + 1] = l
      end
      local c = stack.count(lines)
      local label = ("stack trace · %d frames%s"):format(
        c.frames,
        c.inner > 0 and (" · %d inner"):format(c.inner) or ""
      )
      local value = { lines = lines }
      if srcs then
        value.srcs = { src }
        for i, l in ipairs(srcs) do
          value.srcs[i + 1] = l
        end
      end
      parts[#parts + 1] = { kind = "stack", label = label, src = src, value = value }
    else
      parts[#parts + 1] = {
        kind = "lines",
        label = ("%d more lines"):format(#cont),
        src = srcs and srcs[1] or src + 1,
        value = cont,
        srcs = srcs,
      }
    end
  end
  local payload = embed.payload(message, src)
  if payload then
    parts[#parts + 1] = payload
  end
  return #parts > 0 and parts or nil
end

--- Whether a message opens or closes an HTTP request (ASP.NET Core's hosting
--- log: `Request starting HTTP/1.1 GET …`, `Request finished HTTP/1.1 GET … 200`).
---@param message string
---@return "request"|"response"|nil
function M.dir(message)
  if message:sub(1, 16) == "Request starting" then
    return "request"
  end
  if message:sub(1, 16) == "Request finished" then
    return "response"
  end
  return nil
end

return M
