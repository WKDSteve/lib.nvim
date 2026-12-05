---@module 'lib.lua.logview.timeline'
--- The timeline of a reading copy (`gl`, `:Case log timeline`): what happened
--- when, from the times of the entries.
---
--- `build` divides the time into columns of a round length (5 min, 1 h, ...)
--- and counts per column the entries, the errors, the warnings and -- in a
--- merged view -- the entries of each log; it lists the events worth seeing on
--- the way: errors (the first of each column), messages the catalog knows (the
--- first of each), gaps, the start and end of each session (`corr.sessionId`)
--- and requests that took long (`dur_ms`). Three renderings of one model:
---   text      rows of block characters, for Neovim's float
---   markdown  a table per column with a bar, for the live view and the export
---             (mdview.nvim renders no Mermaid and drops inline SVG)
---   mermaid   a `gantt` chart (logs as sections, errors as milestones), for an
---             exported file read on GitHub, in Obsidian or VS Code
---
--- Times are on the clock of a time mode (`range`): the original clock,
--- UTC or since the first entry. A log whose times have no date (every timed
--- entry `dated == false`, put on day 0 by `merge.place_alone`) is drawn
--- on its clock alone: no date row, no date anywhere, `day 2` past midnight.
---
--- Pure: no `vim.api`, no `os.*` (casedesk-web gets the model).

local range = require("lib.lua.logview.range")
local time = require("lib.lua.time.parse")

local M = {}

local MS_SECOND = 1000
local MS_MINUTE = 60 * MS_SECOND
local MS_HOUR = 60 * MS_MINUTE
local MS_DAY = 24 * MS_HOUR

--- Column lengths, shortest first: the first that fits the span into the
--- columns asked for wins.
M.STEPS = {
  MS_SECOND,
  2 * MS_SECOND,
  5 * MS_SECOND,
  10 * MS_SECOND,
  15 * MS_SECOND,
  30 * MS_SECOND,
  MS_MINUTE,
  2 * MS_MINUTE,
  5 * MS_MINUTE,
  10 * MS_MINUTE,
  15 * MS_MINUTE,
  30 * MS_MINUTE,
  MS_HOUR,
  2 * MS_HOUR,
  3 * MS_HOUR,
  6 * MS_HOUR,
  12 * MS_HOUR,
  MS_DAY,
  2 * MS_DAY,
  7 * MS_DAY,
  30 * MS_DAY,
  365 * MS_DAY,
}

--- Most columns: a terminal is rarely wider, and the model holds one table
--- per column; guards against a caller passing a window width in pixels (SEC-32).
M.MAX_BUCKETS = 400

--- Most events listed: a log with a thousand errors lists the first error of
--- each column, but a float of more than a few hundred rows is not read (SEC-32).
M.MAX_EVENTS = 200

--- Longest text of an event (an error message can be a whole stack trace in one line).
M.EVENT_TEXT = 100

---@alias Lib.Logview.TimelineEventKind "error"|"known"|"gap"|"session_start"|"session_end"|"slow"

---@class Lib.Logview.TimelineEvent
---@field kind Lib.Logview.TimelineEventKind
---@field t integer  when, on the model's clock
---@field t_end? integer  a gap or a request: when it ended
---@field pos? integer  the entry (position in `doc.entries`); a gap: the entry after it
---@field src? integer  the original line of that entry (in its own log)
---@field text string
---@field tag? string  the log of a merged view
---@field count? integer  error: errors in its column; known: entries the catalog item names

---@class Lib.Logview.TimelineBucket
---@field from integer  first millisecond (on the model's clock)
---@field n integer  entries
---@field errors integer
---@field warns integer
---@field by_tag? table<string, integer>  a merged view: entries per log

---@class Lib.Logview.Timeline
---@field mode Lib.Logview.RangeMode
---@field from integer  start of the first column
---@field to integer  end of the last column (exclusive)
---@field step integer  milliseconds per column
---@field buckets Lib.Logview.TimelineBucket[]
---@field max integer  most entries in one column
---@field tags? string[]  the logs of a merged view, in order of their first entry
---@field events Lib.Logview.TimelineEvent[]
---@field events_dropped integer  events over `MAX_EVENTS` (gaps go first, the shortest first)
---@field total integer  timed entries counted
---@field untimed integer  entries without a time (not on the timeline)
---@field errors integer
---@field warns integer
---@field range? Lib.Logview.Range  the range it was built for
---@field undated? boolean  every timed entry has a clock without a date: shown without dates

---@class Lib.Logview.TimelineOpts
---@field mode Lib.Logview.RangeMode
---@field base? integer  the first time of the doc (the zero of "relative")
---@field range? Lib.Logview.Range  bounds (its open sides: the entries')
---@field columns? integer  columns wanted (default 60, at most `MAX_BUCKETS`)
---@field level_of? fun(e: Lib.Logview.Entry): string|nil  default `e.level`
---@field tag_of? fun(e: Lib.Logview.Entry): string|nil  the log of an entry (merged view)
---@field known? table<integer, integer[]>  position -> catalog items naming it (`catalog.match`)
---@field known_title? fun(k: integer): string  title of catalog item `k`
---@field gap_ms? integer  smallest gap listed (0 or nil: none; never under two columns)
---@field slow_ms? integer  smallest request duration listed (0 or nil: none)

---@param text string
---@return string
local function one_line(text)
  local s = tostring(text or ""):gsub("[\r\n]+", " "):gsub("%s+", " ")
  if #s > M.EVENT_TEXT then
    -- Not inside a UTF-8 character: back up over continuation bytes.
    local stop = M.EVENT_TEXT
    while stop > 0 and s:byte(stop + 1) and s:byte(stop + 1) >= 0x80 and s:byte(stop + 1) < 0xC0 do
      stop = stop - 1
    end
    s = s:sub(1, stop) .. "…"
  end
  return s
end

--- The column length for a span and a column count.
---@param span integer
---@param columns integer
---@return integer
function M.step_for(span, columns)
  for _, step in ipairs(M.STEPS) do
    if math.ceil(span / step) <= columns then
      return step
    end
  end
  -- Beyond the list (a .NET DateTime.MinValue beside today): whole multiples
  -- of the last step, as many as the columns need.
  local last = M.STEPS[#M.STEPS]
  return last * math.max(1, math.ceil(span / (columns * last)))
end

--- The next column length after `step`: the next in the list, beyond it twice as long.
---@param step integer
---@return integer
local function longer(step)
  for _, s in ipairs(M.STEPS) do
    if s > step then
      return s
    end
  end
  return step * 2
end

--- Build the timeline of a list of entries (`{ pos, e }`, as the reading copy
--- shows them before folding).
---@param items { pos: integer, e: Lib.Logview.Entry }[]
---@param opts Lib.Logview.TimelineOpts
---@return Lib.Logview.Timeline|nil model  nil when no entry has a time
---@return string|nil err
function M.build(items, opts)
  assert(type(opts) == "table" and range.valid_mode(opts.mode), "timeline: opts.mode is required")
  local mode, base = opts.mode, opts.base
  local level_of = opts.level_of or function(e)
    return e.level
  end
  local columns = math.max(1, math.min(math.floor(tonumber(opts.columns) or 60), M.MAX_BUCKETS))

  -- The times on the model's clock, and the span.
  local ts, first, last, untimed = {}, nil, nil, 0
  local undated = true
  for k, it in ipairs(items) do
    local t = range.clock_of(it.e, mode, base)
    ts[k] = t
    if t then
      if it.e.dated ~= false then
        undated = false
      end
      if not first or t < first then
        first = t
      end
      if not last or t > last then
        last = t
      end
    else
      untimed = untimed + 1
    end
  end
  local r = opts.range
  local lo = r and r.from or first
  local hi = r and r.to or (last and last + 1)
  if not (lo and hi) then
    return nil, "no entry with a time"
  end
  if hi <= lo then
    hi = lo + 1
  end
  local step = M.step_for(hi - lo, columns)
  local from = math.floor(lo / step) * step
  local count = math.max(1, math.ceil((hi - from) / step))
  -- Never more columns than `MAX_BUCKETS`, however the start aligns.
  while count > M.MAX_BUCKETS do
    step = longer(step)
    from = math.floor(lo / step) * step
    count = math.max(1, math.ceil((hi - from) / step))
  end
  local to = from + count * step

  ---@type Lib.Logview.TimelineBucket[]
  local buckets = {}
  for b = 1, count do
    buckets[b] = { from = from + (b - 1) * step, n = 0, errors = 0, warns = 0 }
  end

  local events, tags, tag_seen = {}, nil, {}
  local total, errors, warns, max = 0, 0, 0, 0
  local known_seen, known_event = {}, {}
  local sessions, session_order = {}, {}
  local prev_t
  local gap_ms = tonumber(opts.gap_ms) or 0
  -- A gap shorter than two columns does not show on the chart: on a timeline of
  -- 6 h columns over ten days, 5-minute gaps are hundreds of events of noise.
  if gap_ms > 0 then
    gap_ms = math.max(gap_ms, 2 * step)
  end
  local slow_ms = tonumber(opts.slow_ms) or 0
  -- The error event of each column (one per column, counting the others).
  local error_event = {}

  for k, it in ipairs(items) do
    local t, e = ts[k], it.e
    if t and t >= from and t < to then
      local b = math.floor((t - from) / step) + 1
      local bucket = buckets[b]
      total = total + 1
      bucket.n = bucket.n + 1
      if bucket.n > max then
        max = bucket.n
      end
      local tag = opts.tag_of and opts.tag_of(e) or nil
      if tag then
        bucket.by_tag = bucket.by_tag or {}
        bucket.by_tag[tag] = (bucket.by_tag[tag] or 0) + 1
        if not tag_seen[tag] then
          tag_seen[tag] = true
          tags = tags or {}
          tags[#tags + 1] = tag
        end
      end
      local level = level_of(e)
      if level == "error" or level == "fatal" then
        bucket.errors = bucket.errors + 1
        errors = errors + 1
        local ev = error_event[b]
        if ev then
          ev.count = ev.count + 1
        else
          ev = {
            kind = "error",
            t = t,
            pos = it.pos,
            src = e.src,
            text = one_line(e.text),
            tag = tag,
            count = 1,
          }
          error_event[b] = ev
          events[#events + 1] = ev
        end
      elseif level == "warn" then
        bucket.warns = bucket.warns + 1
        warns = warns + 1
      end
      local named = opts.known and opts.known[it.pos] or {} ---@type integer[]
      for _, ki in ipairs(named) do
        if known_seen[ki] then
          known_event[ki].count = known_event[ki].count + 1
        else
          known_seen[ki] = true
          local title = opts.known_title and opts.known_title(ki) or ("catalog item " .. ki)
          local ev = {
            kind = "known",
            t = t,
            pos = it.pos,
            src = e.src,
            text = one_line(title),
            tag = tag,
            count = 1,
          }
          known_event[ki] = ev
          events[#events + 1] = ev
        end
      end
      if gap_ms > 0 and prev_t and t - prev_t >= gap_ms then
        events[#events + 1] = {
          kind = "gap",
          t = prev_t,
          t_end = t,
          pos = it.pos,
          src = e.src,
          -- The length only: each rendering says "without an entry" in its language.
          text = (time.delta(t - prev_t):gsub("^[+-]", "")),
          tag = tag,
        }
      end
      if not prev_t or t > prev_t then
        prev_t = t
      end
      local sid = e.corr and e.corr.sessionId
      if sid then
        local sess = sessions[sid]
        if not sess then
          sess = {
            first = t,
            first_pos = it.pos,
            first_src = e.src,
            last = t,
            last_pos = it.pos,
            last_src = e.src,
            tag = tag,
          }
          sessions[sid] = sess
          session_order[#session_order + 1] = sid
        elseif t >= sess.last then
          sess.last, sess.last_pos, sess.last_src = t, it.pos, e.src
        end
      end
      local dur = tonumber(e.dur_ms)
      if slow_ms > 0 and dur and dur >= slow_ms then
        events[#events + 1] = {
          kind = "slow",
          t = t,
          t_end = t + dur,
          pos = it.pos,
          src = e.src,
          text = one_line(e.text),
          tag = tag,
        }
      end
    end
  end
  for _, sid in ipairs(session_order) do
    local sess = sessions[sid]
    local short = tostring(sid):sub(1, 12)
    events[#events + 1] = {
      kind = "session_start",
      t = sess.first,
      t_end = sess.last,
      pos = sess.first_pos,
      src = sess.first_src,
      text = "session " .. short,
      tag = sess.tag,
    }
    if sess.last_pos ~= sess.first_pos then
      events[#events + 1] = {
        kind = "session_end",
        t = sess.last,
        pos = sess.last_pos,
        src = sess.last_src,
        text = "session " .. short,
        tag = sess.tag,
      }
    end
  end
  -- By time; at the same time in the order they were found (a stable sort by hand:
  -- table.sort is not stable).
  for k, ev in ipairs(events) do
    ev._k = k
  end
  table.sort(events, function(a, b)
    if a.t ~= b.t then
      return a.t < b.t
    end
    return a._k < b._k
  end)
  for _, ev in ipairs(events) do
    ev._k = nil
  end
  local dropped = 0
  if #events > M.MAX_EVENTS then
    -- Over the cap, gaps go first (the shortest first), never an error for a
    -- gap: cutting by time would drop everything after the 200th event.
    dropped = #events - M.MAX_EVENTS
    local ranked = {}
    for k, ev in ipairs(events) do
      ranked[k] = { ev = ev, k = k }
    end
    table.sort(ranked, function(a, b)
      local ga, gb = a.ev.kind == "gap", b.ev.kind == "gap"
      if ga ~= gb then
        return gb
      end
      if ga then
        local la, lb = a.ev.t_end - a.ev.t, b.ev.t_end - b.ev.t
        if la ~= lb then
          return la > lb
        end
      end
      return a.k < b.k
    end)
    local keep = {}
    for k = 1, M.MAX_EVENTS do
      keep[ranked[k].ev] = true
    end
    local kept = {}
    for _, ev in ipairs(events) do
      if keep[ev] then
        kept[#kept + 1] = ev
      end
    end
    events = kept
  end

  return {
    mode = mode,
    from = from,
    to = to,
    step = step,
    buckets = buckets,
    max = max,
    tags = tags,
    events = events,
    events_dropped = dropped,
    total = total,
    untimed = untimed,
    errors = errors,
    warns = warns,
    range = r,
    undated = (undated and first ~= nil) or nil,
  }
end

-- ── Text ───────────────────────────────────────────────────────────────

--- Bar heights, one eighth each.
local BARS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }
local EMPTY = "·"

--- Width of the row labels (`entries`, `errors`, a log's tag).
M.LABEL_WIDTH = 10

--- `5 min`, `1 h`, `2 d`: a column's length.
---@param ms integer
---@return string
function M.step_text(ms)
  if ms < MS_MINUTE then
    return ("%d s"):format(ms / MS_SECOND)
  end
  if ms < MS_HOUR then
    return ("%d min"):format(ms / MS_MINUTE)
  end
  if ms < MS_DAY then
    return ("%d h"):format(ms / MS_HOUR)
  end
  return ("%d d"):format(ms / MS_DAY)
end

--- `day 2`: the day of a time in a log without a date (day 0 is `day 1`).
---@param t integer
---@return string
local function day_word(t)
  return ("day %d"):format(math.floor(t / MS_DAY) + 1)
end

--- A time on the model's clock: `00:40:00` (`+00:40:00` relative); with the
--- date `2026-03-02 00:40`, in a log without a date `day 2 00:40` (`00:40` on
--- the first day).
--- `minutes`: without the seconds when the columns are whole minutes (a
--- column's start then never has any).
---@param model Lib.Logview.Timeline
---@param t integer
---@param with_date? boolean
---@param minutes? boolean
---@return string
function M.time_text(model, t, with_date, minutes)
  local cut = (minutes and model.step >= MS_MINUTE) and 5 or 8
  if model.mode == "relative" then
    local sign = t < 0 and "-" or "+"
    local a = math.abs(t)
    local days = math.floor(a / MS_DAY)
    local clock = time.format(a - days * MS_DAY, "time"):sub(1, cut)
    return days > 0 and ("%s%dd %s"):format(sign, days, clock) or (sign .. clock)
  end
  if with_date and model.undated then
    local clock = time.format(t, "time"):sub(1, cut)
    if math.floor(t / MS_DAY) ~= 0 then
      return day_word(t) .. " " .. clock
    end
    return clock
  end
  if with_date then
    return time.format(t, "datetime"):sub(1, 11 + cut)
  end
  return time.format(t, "time"):sub(1, cut)
end

--- `2026-03-02 22:30 – 2026-03-03 02:15`, the date once on the same day.
---@param model Lib.Logview.Timeline
---@return string
local function span_text(model)
  local a = M.time_text(model, model.from, true, true)
  local b = M.time_text(model, model.to, true, true)
  if model.mode ~= "relative" and not model.undated and a:sub(1, 10) == b:sub(1, 10) then
    b = b:sub(12)
  end
  return a .. " – " .. b
end

--- Height 0..8 of a count against the largest (log scale: one entry beside a
--- thousand still shows).
---@param n integer
---@param max integer
---@return integer
local function height(n, max)
  if n <= 0 or max <= 0 then
    return 0
  end
  if max == 1 then
    return 8
  end
  return math.max(1, math.min(8, math.ceil(8 * math.log(1 + n) / math.log(1 + max))))
end

--- Characters of a UTF-8 text (its display width for the texts used here).
---@param s string
---@return integer
local function chars(s)
  return #(s:gsub("[\128-\191]", ""))
end

---@param s string
---@param w integer
---@return string
local function pad(s, w)
  -- By characters, not bytes: a tag may hold umlauts (`Prüfung`), and a cut
  -- inside one would leave the label narrower than `w` and shift every column
  -- the cursor maps to a bucket.
  if chars(s) > w - 1 then
    local n = 0
    for i = 1, #s do
      local b = s:byte(i)
      if b < 0x80 or b >= 0xC0 then
        n = n + 1
        if n == w then
          s = s:sub(1, i - 1)
          break
        end
      end
    end
  end
  return s .. string.rep(" ", w - chars(s))
end

local EVENT_WORD = {
  error = "error",
  known = "known",
  gap = "gap",
  session_start = "session ▶",
  session_end = "session ■",
  slow = "slow",
}
local EVENT_HL = {
  error = "CaselogError",
  known = "CaselogKnown",
  gap = "CaselogGap",
  session_start = "CaselogKind",
  session_end = "CaselogKind",
  slow = "CaselogWarn",
}

---@class Lib.Logview.TimelineText
---@field lines string[]
---@field hl { [1]: integer, [2]: integer, [3]: integer, [4]: string }[]  row (0-based), byte from, byte to, group
---@field bar_rows table<integer, true>  rows (1-based) of bars: a column there is a bucket
---@field label_width integer  display columns before the first bucket
---@field events table<integer, Lib.Logview.TimelineEvent>  row (1-based) -> event

--- The timeline as text rows: a head, the axis, a row of bars for the entries,
--- the errors, the warnings and (merged view) each log, then the events.
---@param model Lib.Logview.Timeline
---@param opts? { title?: string }
---@return Lib.Logview.TimelineText
function M.text(model, opts)
  opts = opts or {}
  local lines, hl, bar_rows, events = {}, {}, {}, {}
  local W = M.LABEL_WIDTH
  local n = #model.buckets
  local function add(line, groups)
    lines[#lines + 1] = line
    for _, g in ipairs(groups or {}) do
      hl[#hl + 1] = { #lines - 1, g[1], g[2], g[3] }
    end
  end

  local head = ("%s%s (%s) · %s/column · %d entries"):format(
    opts.title and (opts.title .. " · ") or "",
    span_text(model),
    model.mode,
    M.step_text(model.step),
    model.total
  )
  if model.errors > 0 or model.warns > 0 then
    head = head
      .. (" · %d error%s · %d warning%s"):format(
        model.errors,
        model.errors == 1 and "" or "s",
        model.warns,
        model.warns == 1 and "" or "s"
      )
  end
  if model.untimed > 0 then
    head = head .. (" · %d without time"):format(model.untimed)
  end
  add(head, { { 0, #head, "CaselogHeader" } })
  add("")

  -- Axis: a label every `every` columns, never overlapping; a date row when
  -- the timeline crosses midnight (not in relative time).
  local label_w = model.step < MS_MINUTE and 9 or 6
  local every = label_w
  local function axis_label(t)
    if model.mode == "relative" then
      return M.time_text(model, t):sub(1, label_w - 1)
    end
    if model.step >= MS_DAY then
      return model.undated and day_word(t) or time.format(t, "datetime"):sub(6, 10)
    end
    return time.format(t, "time"):sub(1, label_w - 1)
  end
  local crosses = model.mode ~= "relative"
    and not model.undated
    and math.floor(model.from / MS_DAY) ~= math.floor((model.to - 1) / MS_DAY)
  if crosses then
    -- The date at the first column of each day, where it fits.
    local cells, free = {}, 1
    for b = 1, n do
      cells[b] = " "
    end
    for b = 1, n do
      local t = model.buckets[b].from
      local day = math.floor(t / MS_DAY)
      local starts = b == 1 or day ~= math.floor(model.buckets[b - 1].from / MS_DAY)
      -- `03-02`: the year stands in the head.
      local d = time.format(t, "datetime"):sub(6, 10)
      if starts and b >= free and b + #d - 1 <= n then
        for i = 1, #d do
          cells[b + i - 1] = d:sub(i, i)
        end
        free = b + #d + 1
      end
    end
    local line = pad("date", W) .. table.concat(cells)
    add(line, { { 0, #line, "CaselogTime" } })
  end
  local axis = {}
  local col = 1
  while col <= n do
    local label = axis_label(model.buckets[col].from)
    if col + #label - 1 <= n then
      axis[#axis + 1] = label .. string.rep(" ", every - #label)
      col = col + every
    else
      axis[#axis + 1] = string.rep(" ", n - col + 1)
      col = n + 1
    end
  end
  local axis_line = pad(model.mode == "relative" and "since" or "time", W) .. table.concat(axis)
  add(axis_line, { { 0, #axis_line, "CaselogTime" } })

  ---@param label string
  ---@param count fun(b: Lib.Logview.TimelineBucket): integer
  ---@param group string
  ---@param baseline boolean  an empty column shows `·`
  local function bar_row(label, count, group, baseline)
    local max = 0
    for _, b in ipairs(model.buckets) do
      max = math.max(max, count(b))
    end
    local cells, groups = {}, {}
    local label_cell = pad(label, W)
    local byte = #label_cell
    for _, b in ipairs(model.buckets) do
      local h = height(count(b), max)
      local cell = h > 0 and BARS[h] or (baseline and EMPTY or " ")
      cells[#cells + 1] = cell
      if h > 0 then
        groups[#groups + 1] = { byte, byte + #cell, group }
      end
      byte = byte + #cell
    end
    local line = label_cell .. table.concat(cells)
    groups[#groups + 1] = { 0, #label_cell, "CaselogSource" }
    add(line, groups)
    bar_rows[#lines] = true
  end

  bar_row("entries", function(b)
    return b.n
  end, "CaselogText", true)
  if model.errors > 0 then
    bar_row("errors", function(b)
      return b.errors
    end, "CaselogError", false)
  end
  if model.warns > 0 then
    bar_row("warnings", function(b)
      return b.warns
    end, "CaselogWarn", false)
  end
  for _, tag in ipairs(model.tags or {}) do
    bar_row(tag, function(b)
      return b.by_tag and b.by_tag[tag] or 0
    end, "CaselogFile", true)
  end

  add("")
  if #model.events == 0 then
    add("no events (errors, known messages, gaps, sessions, slow requests)", {
      { 0, 64, "CaselogInfo" },
    })
  else
    local title = "events (<CR> jumps to the entry; <CR> on a column filters to it)"
    add(title, { { 0, #title, "CaselogHeader" } })
    local word_w = 10
    for _, ev in ipairs(model.events) do
      local t = M.time_text(model, ev.t)
      local word = EVENT_WORD[ev.kind]
      local text = ev.text
      if ev.kind == "gap" then
        text = text .. " without an entry"
      elseif ev.kind == "error" and (ev.count or 1) > 1 then
        text = text .. (" (+%d more in this column)"):format(ev.count - 1)
      elseif ev.kind == "known" and (ev.count or 1) > 1 then
        text = text .. (" (%d entries)"):format(ev.count)
      elseif ev.kind == "session_start" and ev.t_end then
        text = text .. (" (%s)"):format(time.delta(ev.t_end - ev.t):gsub("^[+-]", ""))
      elseif ev.kind == "slow" and ev.t_end then
        text = text .. (" [%s]"):format(time.delta(ev.t_end - ev.t):gsub("^[+-]", ""))
      end
      local tag = ev.tag and (ev.tag .. " ") or ""
      local prefix = ("  %s  "):format(t)
      local wordcol = word .. string.rep(" ", math.max(1, word_w - chars(word)))
      local line = prefix .. wordcol .. tag .. text
      local groups = {
        { 0, #prefix, "CaselogTime" },
        { #prefix, #prefix + #word, EVENT_HL[ev.kind] },
      }
      if tag ~= "" then
        groups[#groups + 1] = { #prefix + #wordcol, #prefix + #wordcol + #tag, "CaselogFile" }
      end
      add(line, groups)
      events[#lines] = ev
    end
    if model.events_dropped > 0 then
      add(("  … %d more events not listed"):format(model.events_dropped))
    end
  end
  return { lines = lines, hl = hl, bar_rows = bar_rows, label_width = W, events = events }
end

-- ── Markdown ───────────────────────────────────────────────────────────

local MODE_WORD =
  { original = "wie geschrieben", utc = "UTC", relative = "seit dem ersten Eintrag" }
local EVENT_DE = {
  error = "Fehler",
  known = "Bekannt",
  gap = "Lücke",
  session_start = "Session-Start",
  session_end = "Session-Ende",
  slow = "Langsam",
}

--- Width of the bar column of the Markdown table, in characters.
M.BAR_WIDTH = 20

local HBARS = { "▏", "▎", "▍", "▌", "▋", "▊", "▉", "█" }

--- A horizontal bar of `n` against `max`, in eighths of a character.
---@param n integer
---@param max integer
---@param width integer
---@return string
local function hbar(n, max, width)
  if n <= 0 or max <= 0 then
    return ""
  end
  local eighths = math.max(1, math.floor(n / max * width * 8 + 0.5))
  local full, rest = math.floor(eighths / 8), eighths % 8
  return string.rep("█", full) .. (rest > 0 and HBARS[rest] or "")
end

---@param model Lib.Logview.Timeline
---@param b Lib.Logview.TimelineBucket
---@return string
local function tags_text(model, b)
  local parts = {}
  for _, tag in ipairs(model.tags or {}) do
    local n = b.by_tag and b.by_tag[tag]
    if n then
      parts[#parts + 1] = ("%s %d"):format(tag, n)
    end
  end
  return table.concat(parts, " · ")
end

--- The detail an event adds to its text (`+3 more in this column`, a duration).
---@param ev Lib.Logview.TimelineEvent
---@param german boolean
---@return string
local function event_detail(ev, german)
  local function span()
    return (time.delta(ev.t_end - ev.t):gsub("^[+-]", ""))
  end
  if ev.kind == "error" and (ev.count or 1) > 1 then
    return german and (" (+%d weitere in dieser Spalte)"):format(ev.count - 1)
      or (" (+%d more in this column)"):format(ev.count - 1)
  elseif ev.kind == "known" and (ev.count or 1) > 1 then
    return german and (" (%d Einträge)"):format(ev.count) or (" (%d entries)"):format(ev.count)
  elseif (ev.kind == "session_start" or ev.kind == "slow") and ev.t_end then
    return (" (%s)"):format(span())
  end
  return ""
end

--- The timeline as a Markdown section: a head, one table row per column (a
--- run of empty columns as one row), the events as a list. `links`: each
--- column links `range/<from>/<to>` and each event `entry/<n>` (the live view
--- hands a click back).
---@param model Lib.Logview.Timeline
---@param opts? { links?: boolean, heading?: string }
---@return string[]
function M.markdown(model, opts)
  opts = opts or {}
  local escape = require("lib.lua.logview.export").escape
  local out = { opts.heading or "## Zeitstrahl", "" }
  out[#out + 1] = "| | |"
  out[#out + 1] = "| --- | --- |"
  out[#out + 1] = ("| Zeitraum | %s (%s) |"):format(span_text(model), MODE_WORD[model.mode])
  out[#out + 1] = ("| Spalte | %s |"):format(M.step_text(model.step))
  local counts = ("%d (%d Fehler, %d Warnung%s)"):format(
    model.total,
    model.errors,
    model.warns,
    model.warns == 1 and "" or "en"
  )
  if model.untimed > 0 then
    counts = counts .. (", %d ohne Zeit"):format(model.untimed)
  end
  out[#out + 1] = ("| Einträge | %s |"):format(counts)
  out[#out + 1] = ""

  local with_tags = model.tags ~= nil
  out[#out + 1] = "| Zeit | Einträge | Fehler | Warnungen | "
    .. (with_tags and "Logs | " or "")
    .. "Verlauf |"
  out[#out + 1] = "| --- | ---: | ---: | ---: | " .. (with_tags and "--- | " or "") .. "--- |"
  local prev_day
  local function label(t)
    local day = math.floor(t / MS_DAY)
    local text = M.time_text(model, t, model.mode ~= "relative" and day ~= prev_day, true)
    prev_day = day
    return text
  end
  local buckets, k = model.buckets, 1
  while k <= #buckets do
    local b = buckets[k]
    if b.n == 0 then
      local j = k
      while j < #buckets and buckets[j + 1].n == 0 do
        j = j + 1
      end
      local text = label(b.from)
      if j > k then
        text = ("%s – %s"):format(
          text,
          M.time_text(model, buckets[j].from + model.step, false, true)
        )
      end
      out[#out + 1] = ("| _%s_ | 0 | | | %s|"):format(text, with_tags and "| " or "")
      k = j + 1
    else
      local text = label(b.from)
      if opts.links then
        text = ("[%s](range/%d/%d)"):format(text, b.from, b.from + model.step)
      end
      out[#out + 1] = ("| %s | %d | %s | %s | %s%s |"):format(
        text,
        b.n,
        b.errors > 0 and tostring(b.errors) or "",
        b.warns > 0 and tostring(b.warns) or "",
        with_tags and (escape(tags_text(model, b)) .. " | ") or "",
        hbar(b.n, model.max, M.BAR_WIDTH)
      )
      k = k + 1
    end
  end
  out[#out + 1] = ""

  if #model.events > 0 then
    out[#out + 1] = "### Ereignisse"
    out[#out + 1] = ""
    for _, ev in ipairs(model.events) do
      local where = ev.src and ("Z. %d"):format(ev.src) or "Eintrag"
      if ev.tag then
        where = escape(ev.tag) .. " " .. where
      end
      local link = (opts.links and ev.pos) and ("[%s](entry/%d)"):format(where, ev.pos)
        or ("(%s)"):format(where)
      out[#out + 1] = ("- `%s` **%s** %s%s %s"):format(
        M.time_text(model, ev.t),
        EVENT_DE[ev.kind],
        escape(ev.kind == "gap" and (ev.text .. " ohne Eintrag") or ev.text),
        escape(event_detail(ev, true)),
        link
      )
    end
    if model.events_dropped > 0 then
      out[#out + 1] = ("- _… %d weitere Ereignisse nicht aufgeführt_"):format(
        model.events_dropped
      )
    end
    out[#out + 1] = ""
  end
  return out
end

-- ── Mermaid ────────────────────────────────────────────────────────────

--- Most tasks per section of the Mermaid chart: a chart of hundreds of bars
--- is not read, and Mermaid lays out every one (SEC-32).
M.MERMAID_PER_SECTION = 40

---@param out string[]
---@param list string[]
local function append(out, list)
  for _, l in ipairs(list) do
    out[#out + 1] = l
  end
end

--- A task name Mermaid reads: no `:` (it ends the name), no `;` or `#`
--- (statement and comment marks), one line, at most 60 bytes.
---@param s string
---@return string
local function task_name(s)
  local name = one_line(s):gsub("[:;#]", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if #name > 60 then
    local stop = 60
    while
      stop > 0
      and name:byte(stop + 1)
      and name:byte(stop + 1) >= 0x80
      and name:byte(stop + 1) < 0xC0
    do
      stop = stop - 1
    end
    name = name:sub(1, stop) .. "…"
  end
  return name ~= "" and name or "-"
end

--- The timeline as a Mermaid `gantt` chart in a fenced block: one section of
--- active spans per log (or for all entries), then the errors (milestones),
--- known messages, sessions, slow requests and gaps.
---@param model Lib.Logview.Timeline
---@param opts? { title?: string, heading?: string }
---@return string[]
function M.mermaid(model, opts)
  opts = opts or {}
  -- A log without a date: the day of the month counts the days (`1 08:00:00.000`),
  -- so no 1970 stands in the chart; the axis shows clocks.
  -- Past day 31, or before day 1 (a clock that UTC moves past the first
  -- midnight), the day of the month has no number for it: then the days count
  -- from 1970-01-01 and a day axis shows the day of the year (`%j`).
  local first, last = model.buckets[1], model.buckets[#model.buckets]
  local by_month = model.undated
    and (first == nil or (first.from >= 0 and math.floor((last.from + model.step) / MS_DAY) < 31))
  local function stamp(t)
    if by_month then
      local day = math.floor(t / MS_DAY)
      return ("%d %s"):format(day + 1, time.format(t - day * MS_DAY, "time"))
    end
    return time.format(t, "datetime")
  end
  local axis = model.step >= MS_DAY and (model.undated and (by_month and "%d" or "%j") or "%m-%d")
    or (model.step < MS_MINUTE and "%H:%M:%S" or "%H:%M")
  local out = {}
  if opts.heading then
    out[#out + 1] = opts.heading
    out[#out + 1] = ""
  end
  out[#out + 1] = "```mermaid"
  out[#out + 1] = "gantt"
  out[#out + 1] = "  title "
    .. task_name(("%s (%s)"):format(opts.title or "Zeitstrahl", MODE_WORD[model.mode]))
  out[#out + 1] = by_month and "  dateFormat D HH:mm:ss.SSS"
    or "  dateFormat YYYY-MM-DD HH:mm:ss.SSS"
  out[#out + 1] = "  axisFormat " .. axis

  ---@param title string
  ---@param count fun(b: Lib.Logview.TimelineBucket): integer
  local function activity(title, count)
    local spans, k = {}, 1
    local buckets = model.buckets
    while k <= #buckets and #spans < M.MERMAID_PER_SECTION do
      if count(buckets[k]) > 0 then
        local j, n = k, 0
        while j <= #buckets and count(buckets[j]) > 0 do
          n = n + count(buckets[j])
          j = j + 1
        end
        spans[#spans + 1] = ("    %d %s :%s, %s"):format(
          n,
          n == 1 and "Eintrag" or "Einträge",
          stamp(buckets[k].from),
          stamp(buckets[j - 1].from + model.step)
        )
        k = j
      else
        k = k + 1
      end
    end
    if #spans == 0 then
      return
    end
    out[#out + 1] = "  section " .. task_name(title)
    append(out, spans)
  end
  if model.tags then
    for _, tag in ipairs(model.tags) do
      activity(tag, function(b)
        return b.by_tag and b.by_tag[tag] or 0
      end)
    end
  else
    activity("Einträge", function(b)
      return b.n
    end)
  end

  local SECTIONS = {
    { kind = "error", title = "Fehler", tags = "crit, milestone" },
    { kind = "known", title = "Bekannt", tags = "milestone" },
    { kind = "session_start", title = "Sessions", tags = "" },
    { kind = "slow", title = "Langsam", tags = "active" },
    { kind = "gap", title = "Lücken", tags = "done" },
  }
  for _, sec in ipairs(SECTIONS) do
    local tasks = {}
    for _, ev in ipairs(model.events) do
      if ev.kind == sec.kind and #tasks < M.MERMAID_PER_SECTION then
        local label = ev.kind == "gap" and (ev.text .. " ohne Eintrag") or ev.text
        local name = task_name((ev.tag and (ev.tag .. " ") or "") .. label)
        local spanned = ev.t_end and ev.t_end > ev.t
        local tags = sec.tags
        if not spanned and not tags:find("milestone", 1, true) then
          tags = tags == "" and "milestone" or (tags .. ", milestone")
        end
        local when = spanned and ("%s, %s"):format(stamp(ev.t), stamp(ev.t_end))
          or (stamp(ev.t) .. ", 0d")
        tasks[#tasks + 1] = ("    %s :%s%s"):format(name, tags ~= "" and (tags .. ", ") or "", when)
      end
    end
    if #tasks > 0 then
      out[#out + 1] = "  section " .. sec.title
      append(out, tasks)
    end
  end
  out[#out + 1] = "```"
  return out
end

return M
