---@module 'lib.lua.logview.range'
--- A time range of the reading copy (`gz`, `:Case log view --from= --to=`):
--- only the entries between two times, over every time notation the formats
--- write (they all end in `t_ms`, `lib.lua.time.parse`).
---
--- A range is read in a time mode, the one the reading copy shows when it is
--- set, and keeps it when the mode switches later:
---   original  the clock as the log writes it (`t_ms` shifted by the zone the
---             text writes; a log without a zone: as written)
---   utc       `t_ms` on the UTC clock
---   relative  milliseconds since the first timed entry of the doc
---
--- What a range text may be (`parse`):
---   `00:00-01:00`        clocks on the first day of the log in that mode;
---                        `24:00-25:00` is 00:00-01:00 of the next day, an end
---                        before the start (`23:00-01:00`) moves to the next day
---   `2026-10-30 00:00-2026-10-30 01:00`, `2026-10-30` (that day)
---   `10:00-`, `-10:00`   open on one side; a single time is open at the end
---   `+2h`, `-30m`, `±15m` from the entry under the cursor (s, m, h, d; `1h30m`)
---   `m`                  between the two entries marked with `m` (both kept)
--- Sides may also be split by `..`, `–`, ` - `, ` to ` or ` bis `.
--- A log whose times have no date (`ToscaModuleLogs.txt` read alone, its clock
--- put on a day by `merge.place_alone`): clocks only, a date is refused,
--- and the label shows the clock (`day 2 00:30` past midnight), never a date.
--- The end is exclusive: `00:00-01:00` keeps 00:59:59.999, not 01:00:00.000.
---
--- Entries without a time (`apply`): an entry is kept when the timed entries
--- before and after it are both in the range -- it continues them (decision
--- 2026-11-17); otherwise it goes. Where there is no timed entry before it
--- (after it), an open start (end) counts as inside: with `10:00-` the stack
--- trace that ends the log stays. A folded run is kept when its span overlaps
--- the range.
---
--- Pure: no `vim.api`, no `os.*` (casedesk-web runs it).

local time = require("lib.lua.time.parse")

local M = {}

local MS_SECOND = 1000
local MS_MINUTE = 60 * MS_SECOND
local MS_HOUR = 60 * MS_MINUTE
local MS_DAY = 24 * MS_HOUR

--- Longest range text read. The longest meaningful one is two date-times with
--- milliseconds and a separator (`2026-10-30 00:00:00.000 .. 2026-10-30
--- 01:00:00.000`, 53 characters); the cap keeps a pasted log line from being
--- scanned at every `-` (SEC-32).
M.MAX_TEXT = 80

--- Largest clock hour accepted without a date: four days past the first day
--- (`99:00`). Two digits are what the pattern reads anyway.
M.MAX_HOUR = 99

---@alias Lib.Logview.RangeMode "original"|"utc"|"relative"

---@class Lib.Logview.Range
---@field from? integer  first millisecond in the range (nil: open)
---@field to? integer  first millisecond after it (exclusive; nil: open)
---@field mode Lib.Logview.RangeMode  the clock both are on
---@field text string  what was typed
---@field undated? boolean  read in a log without a date: the label shows clocks only

---@class Lib.Logview.RangeCtx
---@field mode Lib.Logview.RangeMode
---@field day0? integer  midnight of the first day of the log on the mode's clock (`M.day0`)
---@field cursor? integer  time of the entry under the cursor on the mode's clock
---@field marks? integer[]  times of the marked entries on the mode's clock
---@field undated? boolean  every timed entry has a clock without a date (`M.undated`)

---@class Lib.Logview.RangeStats
---@field timed_out integer  timed entries outside the range
---@field untimed_kept integer  entries without a time kept as a continuation
---@field untimed_dropped integer  entries without a time that went

--- Whether `mode` is a mode a range is read in.
---@param mode any
---@return boolean
function M.valid_mode(mode)
  return mode == "original" or mode == "utc" or mode == "relative"
end

--- A UTC millisecond on the clock of `mode`.
---@param t integer  `t_ms`
---@param offset_min integer|nil  the zone the entry's text writes
---@param mode Lib.Logview.RangeMode
---@param base integer|nil  the first time of the doc (the zero of "relative")
---@return integer|nil
local function on_clock(t, offset_min, mode, base)
  if mode == "utc" then
    return t
  end
  if mode == "relative" then
    return base and (t - base) or nil
  end
  return t + (offset_min or 0) * MS_MINUTE
end

--- The time of an entry on the clock of `mode` (nil without one).
---@param e Lib.Logview.Entry
---@param mode Lib.Logview.RangeMode
---@param base integer|nil
---@return integer|nil
function M.clock_of(e, mode, base)
  if not e.t_ms then
    return nil
  end
  return on_clock(e.t_ms, e.offset_min, mode, base)
end

--- First and last time of a row on the clock of `mode`: a folded run spans
--- its members (they come from one log, so they share its zone).
---@param e Lib.Logview.Entry
---@param mode Lib.Logview.RangeMode
---@param base integer|nil
---@return integer|nil first
---@return integer|nil last
function M.span_of(e, mode, base)
  local first, last = e.t_ms, e.t_ms
  if e.rep then
    first, last = e.rep.t_first or first, e.rep.t_last or last
  end
  if not first then
    return nil, nil
  end
  ---@cast last integer
  return on_clock(first, e.offset_min, mode, base), on_clock(last, e.offset_min, mode, base)
end

--- Whether every timed entry has a clock without a date (`e.dated == false`;
--- `merge.place_alone` put it on a day): false without a timed entry.
---@param entries { dated?: boolean, t_ms?: integer }[]
---@return boolean
function M.undated(entries)
  local any = false
  for _, e in ipairs(entries) do
    if e.t_ms then
      if e.dated ~= false then
        return false
      end
      any = true
    end
  end
  return any
end

--- Midnight of the first day of the entries on the clock of `mode` (0 in
--- "relative": a clock there counts from the first entry). nil without a
--- timed entry.
---@param entries Lib.Logview.Entry[]
---@param mode Lib.Logview.RangeMode
---@param base integer|nil
---@return integer|nil
function M.day0(entries, mode, base)
  if mode == "relative" then
    return base and 0 or nil
  end
  local first
  for _, e in ipairs(entries) do
    local t = M.clock_of(e, mode, base)
    if t and (not first or t < first) then
      first = t
    end
  end
  if not first then
    return nil
  end
  return math.floor(first / MS_DAY) * MS_DAY
end

---@param s string
---@return string
local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local UNIT = { s = MS_SECOND, m = MS_MINUTE, h = MS_HOUR, d = MS_DAY }

--- Longest duration of a range around the cursor (`+3650d`): ten years. More
--- is a typo, and `+99999999999999999999d` would ask the timeline for 10^17
--- columns.
M.MAX_DURATION_DAYS = 3650

--- `2h`, `30m`, `1h30m` -> milliseconds (nil when it is not a duration).
---@param s string
---@return integer|nil ms
---@return string|nil err  a duration, but longer than `MAX_DURATION_DAYS`
local function duration(s)
  if s == "" then
    return nil
  end
  local total, rest = 0, s
  while rest ~= "" do
    local n, unit, tail = rest:match("^(%d+)%s*([smhd])%s*(.*)$")
    if not n then
      return nil
    end
    total = total + tonumber(n) * UNIT[unit]
    rest = tail
  end
  if total > M.MAX_DURATION_DAYS * MS_DAY then
    return nil, ("a duration is at most %d days"):format(M.MAX_DURATION_DAYS)
  end
  return total
end

---@class Lib.Logview.RangePoint
---@field ms integer
---@field dated boolean  the text wrote a date
---@field day boolean  a date without a time: the whole day
---@field clock? integer  a clock without a date: milliseconds after its midnight (may pass 24 h)

--- One side of a range: a date, a date and a time, or a clock.
---@param s string
---@param ctx Lib.Logview.RangeCtx
---@return Lib.Logview.RangePoint|nil point
---@return string|nil err  set when `s` looks like a time but is not a valid one
local function point(s, ctx)
  local y, mo, d, rest = s:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)(.*)$")
  local h, mi, sec, frac
  if y then
    if ctx.mode == "relative" then
      return nil, "relative time counts from the first entry: give clocks (00:30-01:00), no dates"
    end
    if ctx.undated then
      return nil, "this log writes its clock without a date: give clocks (08:00-09:00, 24:00-25:00)"
    end
    -- `time.parse` checks the calendar (2026-02-30 is no date).
    local stamp = ("%s-%s-%s 00:00:00"):format(y, mo, d)
    local midnight, err = time.parse(stamp)
    if not midnight then
      return nil, ("%s: %s"):format(s, err)
    end
    if rest == "" then
      return { ms = midnight, dated = true, day = true }
    end
    h, mi, sec, frac = rest:match("^[T ]%s*(%d%d?):(%d%d):?(%d?%d?)[.,]?(%d*)$")
    if not h then
      return nil, ("%s: expected HH:MM after the date"):format(s)
    end
    local hh = tonumber(h) --[[@as integer]]
    if hh > 23 then
      return nil, ("%s: hour %d after a date"):format(s, hh)
    end
    local ms = midnight + hh * MS_HOUR
    mi, sec = tonumber(mi), tonumber(sec ~= "" and sec or "0")
    if mi > 59 or sec > 59 then
      return nil, ("%s: invalid time"):format(s)
    end
    ms = ms + mi * MS_MINUTE + sec * MS_SECOND + tonumber(((frac or "") .. "000"):sub(1, 3))
    return { ms = ms, dated = true, day = false }
  end
  h, mi, sec, frac = s:match("^(%d%d?):(%d%d):?(%d?%d?)[.,]?(%d*)$")
  if not h then
    return nil
  end
  local hh, mm, ss = tonumber(h), tonumber(mi), tonumber(sec ~= "" and sec or "0")
  ---@cast hh integer
  ---@cast mm integer
  ---@cast ss integer
  if mm > 59 or ss > 59 or hh > M.MAX_HOUR then
    return nil, ("%s: invalid time"):format(s)
  end
  if not ctx.day0 then
    return nil, "no entry with a time: a clock has no day to stand on"
  end
  local ms = ctx.day0
    + hh * MS_HOUR
    + mm * MS_MINUTE
    + ss * MS_SECOND
    + tonumber(((frac or "") .. "000"):sub(1, 3))
  return { ms = ms, dated = false, day = false, clock = ms - ctx.day0 }
end

--- Separators tried before a single `-` (which a date holds too).
local SEPARATORS = { "..", "–", " - ", " to ", " bis " }

---@param left string
---@param right string
---@param ctx Lib.Logview.RangeCtx
---@return Lib.Logview.Range|nil
---@return string|nil err  set when a side looks like a time and is wrong
local function sides(left, right, ctx)
  left, right = trim(left), trim(right)
  if left == "" and right == "" then
    return nil
  end
  local a, b
  if left ~= "" then
    local p, err = point(left, ctx)
    if not p then
      return nil, err
    end
    a = p
  end
  if right ~= "" then
    local p, err = point(right, ctx)
    if not p then
      return nil, err
    end
    b = p
  end
  local from = a and a.ms or nil
  local to = b and (b.day and b.ms + MS_DAY or b.ms) or nil
  -- A clock beside a date stands on that date's day (`2026-10-30 23:00-01:00`).
  if a and b and a.dated and not b.dated then
    to = math.floor(a.ms / MS_DAY) * MS_DAY + b.clock
  elseif a and b and b.dated and not a.dated then
    from = math.floor(b.ms / MS_DAY) * MS_DAY + a.clock
    if b.day then
      from = b.ms + a.clock
    end
    if from >= to then
      from = from - MS_DAY
    end
  end
  -- A clock end at or before the start is on the next day.
  if from and to and a and b and not b.dated and to <= from then
    to = to + MS_DAY
  end
  if from and to and to <= from then
    return nil, "the end of the range is not after its start"
  end
  return { from = from, to = to, mode = ctx.mode, text = "" }
end

--- Read a range text (see the module head) in the context of a reading copy.
---@param text string
---@param ctx Lib.Logview.RangeCtx
---@return Lib.Logview.Range|nil range
---@return string|nil err
function M.parse(text, ctx)
  if type(text) ~= "string" then
    return nil, "a time range must be a text"
  end
  if type(ctx) ~= "table" or not M.valid_mode(ctx.mode) then
    return nil, "a time range needs a time mode (original, utc, relative)"
  end
  if #text > M.MAX_TEXT then
    return nil, ("a time range is at most %d characters"):format(M.MAX_TEXT)
  end
  local s = trim(text)
  if s == "" then
    return nil, "empty time range"
  end

  local r, err, point_err
  if s == "m" or s == "marks" then
    local marks = ctx.marks or {}
    if #marks ~= 2 then
      return nil, "mark two entries with a time first (m), then m is the range between them"
    end
    local a, b = math.min(marks[1], marks[2]), math.max(marks[1], marks[2])
    r = { from = a, to = b + 1, mode = ctx.mode }
  else
    local sign, rest = s:match("^([+%-])(.*)$")
    if s:sub(1, 2) == "+-" then
      sign, rest = "±", s:sub(3)
    elseif s:sub(1, #"±") == "±" then
      sign, rest = "±", s:sub(#"±" + 1)
    end
    local span, span_err
    if sign then
      span, span_err = duration(trim(rest or ""))
    end
    if span_err then
      return nil, span_err
    end
    if span then
      if not ctx.cursor then
        return nil, "the entry under the cursor has no time"
      end
      if sign == "+" then
        r = { from = ctx.cursor, to = ctx.cursor + span, mode = ctx.mode }
      elseif sign == "-" then
        r = { from = ctx.cursor - span, to = ctx.cursor + 1, mode = ctx.mode }
      else
        r = { from = ctx.cursor - span, to = ctx.cursor + span, mode = ctx.mode }
      end
    end
  end

  if not r then
    for _, sep in ipairs(SEPARATORS) do
      local at = s:find(sep, 1, true)
      if at then
        r, err = sides(s:sub(1, at - 1), s:sub(at + #sep), ctx)
        if r or err then
          break
        end
      end
    end
  end
  if not r and not err then
    -- A single time: from it on (a date alone: that day).
    local p
    p, point_err = point(s, ctx)
    if p then
      r = p.day and { from = p.ms, to = p.ms + MS_DAY, mode = ctx.mode }
        or { from = p.ms, mode = ctx.mode }
    end
  end
  if not r and not err then
    -- A `-` between two sides: every `-` is tried, a date holds two of them.
    local at = s:find("-", 1, true)
    while at do
      local got, e = sides(s:sub(1, at - 1), s:sub(at + 1), ctx)
      if got then
        r, err = got, nil
        break
      end
      err = err or e
      at = s:find("-", at + 1, true)
    end
  end
  if not r then
    return nil,
      err
        or point_err
        or ("cannot read %q as a time range (00:00-01:00, 2026-10-30 23:00-…, +2h, -30m, m)"):format(
          s
        )
  end
  r.text = s
  if ctx.undated and ctx.mode ~= "relative" then
    r.undated = true
  end
  return r
end

--- `+00:30:00`, `+1d 02:00:00`: a millisecond count since the first entry.
---@param ms integer
---@return string
local function relative_text(ms)
  local sign = ms < 0 and "-" or "+"
  local a = math.abs(ms)
  local days = math.floor(a / MS_DAY)
  local clock = time.format(a - days * MS_DAY, "time"):gsub("%.000$", "")
  if days > 0 then
    return ("%s%dd %s"):format(sign, days, clock)
  end
  return sign .. clock
end

--- `2026-10-30 00:00`, seconds and milliseconds only when they are not zero.
---@param ms integer
---@return string
local function point_text(ms)
  return (time.format(ms, "datetime"):gsub("%.000$", ""):gsub("(%d%d:%d%d):00$", "%1"))
end

--- `08:00`, `day 2 00:30`: a clock without a date, the day counted from the
--- first (day 0 of `merge.place_alone`).
---@param ms integer
---@return string
local function clock_text(ms)
  local days = math.floor(ms / MS_DAY)
  local clock =
    time.format(ms - days * MS_DAY, "time"):gsub("%.000$", ""):gsub("(%d%d:%d%d):00$", "%1")
  if days ~= 0 then
    return ("day %d %s"):format(days + 1, clock)
  end
  return clock
end

--- One line for a range: `2026-10-30 00:00 – 01:00`, `from 2026-10-30 10:00`,
--- `+00:30 – +01:00` (relative), `08:00 – 09:00` (a log without a date).
---@param r Lib.Logview.Range
---@return string
function M.label(r)
  local text = r.mode == "relative" and relative_text or (r.undated and clock_text or point_text)
  local a = r.from and text(r.from)
  local b = r.to and text(r.to)
  if a and b then
    -- The same day: the date once.
    local da = a:match("^(%d+%-%d+%-%d+) ")
    local db_date, b_clock = b:match("^(%d+%-%d+%-%d+) (.*)$")
    if da and db_date == da then
      b = b_clock
    end
    return a .. " – " .. b
  end
  if a then
    return "from " .. a
  end
  return "until " .. (b or "?")
end

--- The items inside a range, in order; entries without a time stay where the
--- timed entries around them are both inside (see the module head).
---@generic T : { e: Lib.Logview.Entry }
---@param items T[]
---@param r Lib.Logview.Range
---@param base integer|nil  the first time of the doc (the zero of "relative")
---@return T[] kept
---@return Lib.Logview.RangeStats stats
function M.apply(items, r, base)
  local from, to = r.from, r.to
  -- Per item: true (inside), false (outside), nil (no time).
  local inside = {}
  for k, it in ipairs(items) do
    local first, last = M.span_of(it.e, r.mode, base)
    if first and last then
      inside[k] = (not from or last >= from) and (not to or first < to)
    end
  end
  -- Whether the next timed item after k is inside, scanning backwards; past
  -- the last one, whether the end is open.
  local next_in, after = {}, to == nil
  for k = #items, 1, -1 do
    next_in[k] = after
    if inside[k] ~= nil then
      after = inside[k]
    end
  end
  local kept = {}
  local stats = { timed_out = 0, untimed_kept = 0, untimed_dropped = 0 }
  -- Before the first timed item: whether the start is open.
  local prev_in = from == nil
  for k, it in ipairs(items) do
    local v = inside[k]
    if v == true then
      kept[#kept + 1] = it
      prev_in = true
    elseif v == false then
      stats.timed_out = stats.timed_out + 1
      prev_in = false
    elseif prev_in and next_in[k] then
      kept[#kept + 1] = it
      stats.untimed_kept = stats.untimed_kept + 1
    else
      stats.untimed_dropped = stats.untimed_dropped + 1
    end
  end
  return kept, stats
end

--- The context to read a range text in for a list of entries: the mode, the
--- first day and (optional) the cursor's and the marks' times.
---@param entries Lib.Logview.Entry[]
---@param mode Lib.Logview.RangeMode
---@param base integer|nil
---@param cursor? Lib.Logview.Entry  the entry under the cursor
---@param marks? Lib.Logview.Entry[]  the marked entries
---@return Lib.Logview.RangeCtx
function M.context(entries, mode, base, cursor, marks)
  local ctx = { mode = mode, day0 = M.day0(entries, mode, base) }
  if mode ~= "relative" and M.undated(entries) then
    ctx.undated = true
  end
  if cursor then
    ctx.cursor = M.clock_of(cursor, mode, base)
  end
  if marks then
    local ts = {}
    for _, e in ipairs(marks) do
      local t = M.clock_of(e, mode, base)
      if t then
        ts[#ts + 1] = t
      end
    end
    ctx.marks = ts
  end
  return ctx
end

return M
