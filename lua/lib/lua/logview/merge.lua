---@module 'lib.lua.logview.merge'
--- Several parsed logs -> one doc, entries mixed by time (`:Case log merge`):
--- the services of one Tosca server read side by side, each entry tagged with
--- the file it came from.
---
--- The order is stable: by `t_ms` (UTC when the format writes a zone), ties in
--- the order of the files given, then in the order within the file. An entry
--- without a time keeps its place behind the entry before it in its own file,
--- so a continuation never wanders off to another service.
---
--- A log whose times have no date (a clock only, no date in the file name either,
--- `e.dated = false`) is put on the day of the earliest dated entry of the merge
--- (1970-01-01 when no log has a date): its clock read on that day, the next day
--- when the clock jumps back by more than 12 hours (past midnight). `doc.undated`
--- says which logs and which day, for the notice of `:Case log merge`.
---
--- A log whose times have no zone is read on the zone the other logs write, when
--- they write exactly one (`place_zoneless`): the logs of one machine then stand
--- side by side. That is an assumption, so `doc.zoneless` names it (`zone_text`),
--- and `build`'s `zones` sets the zone of a log (`parse_zones`). It is one offset
--- for the whole log: a log that runs over a change to or from summer time is an
--- hour off on one side of it.
---
--- Pure: no `vim.api`. The entries of the docs given get `file` (their index in
--- `doc.files`); merging builds new docs anyway, the docs are not shared.

local M = {}

--- Longest file tag shown in the source column (display cells).
M.TAG_WIDTH = 24

--- The base name of a path without its extension.
---@param path string
---@return string
local function stem(path)
  local name = require("lib.lua.logview.archive").inner_name(path)
  return name:match("^(.+)%.[^.]+$") or name
end

--- A short tag per file: its base name without the extension, cut to
--- `TAG_WIDTH` (an ellipsis marks the cut); tags that would read the same get
--- their number in front (`2:FileService`).
---@param paths string[]
---@return string[]
function M.tags(paths)
  local tags, seen = {}, {}
  for i, p in ipairs(paths) do
    local t = stem(p)
    -- Characters, not bytes: a name may hold umlauts. `vim` is not needed for
    -- this cut, UTF-8 continuation bytes are skipped by the pattern.
    local chars = {}
    for ch in t:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
      chars[#chars + 1] = ch
    end
    if #chars > M.TAG_WIDTH then
      t = table.concat(chars, "", 1, M.TAG_WIDTH - 1) .. "…"
    end
    tags[i] = t
    seen[t] = (seen[t] or 0) + 1
  end
  for i, t in ipairs(tags) do
    if seen[t] > 1 then
      tags[i] = ("%d:%s"):format(i, t)
    end
  end
  return tags
end

local MS_MINUTE = 60 * 1000
local MS_DAY = 24 * 60 * 60 * 1000
--- A clock that goes back by more than this has passed midnight.
local MS_WRAP = 12 * 60 * 60 * 1000

--- Take back the zone an earlier merge read into `docs`.
---@param docs Lib.Logview.Doc[]
local function forget_zones(docs)
  for _, d in ipairs(docs) do
    for _, e in ipairs(d.entries) do
      if e.zone_assumed then
        if e.t_ms and e.dated ~= false then
          e.t_ms = e.t_ms + e.offset_min * MS_MINUTE
        end
        e.offset_min, e.zone_assumed = nil, nil
      end
    end
  end
end

--- Whether an entry has a time whose zone nobody wrote.
---@param e Lib.Logview.Entry
---@return boolean
local function without_zone(e)
  if e.dated == false then
    return e.clock_ms ~= nil
  end
  return e.t_ms ~= nil and (e.offset_min == nil or e.zone_assumed == true)
end

--- The one offset of a set, nil when it holds none or several.
---@param set table<integer, true>
---@return integer|nil
local function only(set)
  local first = next(set)
  if first == nil or next(set, first) ~= nil then
    return nil
  end
  return first
end

--- Read the times without a zone on a zone, in place (`t_ms` becomes UTC,
--- `offset_min` the zone, `zone_assumed` says that nobody wrote it). The zone of a
--- log is, in this order: the one given in `zones`; the only one its own other
--- entries write; the only one the other logs write. Two different offsets are no
--- answer (machines in two zones, or a change to or from summer time): the times
--- stay as written. `Z` is no evidence, a log in UTC says nothing about the clock
--- of its machine; an offset of `+00:00` is. Screenshots and transcripts follow the
--- logs and are no evidence themselves. Idempotent.
---@param docs Lib.Logview.Doc[]
---@param zones? Lib.Logview.Zones
---@return Lib.Logview.Zoneless|nil  nil: every time has a zone, or no log says anything about one
function M.place_zoneless(docs, zones)
  zones = zones or {}
  forget_zones(docs)
  local all, own, any_zone, any_date = {}, {}, false, false
  for f, d in ipairs(docs) do
    own[f] = {}
    for _, e in ipairs(d.entries) do
      any_date = any_date or (e.t_ms ~= nil and e.dated ~= false)
      if e.offset_min and not d.format.media then
        any_zone = true
        if not e.zulu then
          own[f][e.offset_min], all[e.offset_min] = true, true
        end
      end
    end
  end
  local shared = only(all)
  local logs = {}
  for f, d in ipairs(docs) do
    local given = zones[d.path] or zones["*"]
    -- A log that writes two offsets itself is not read on a third one's word.
    local zone = given or only(own[f]) or (next(own[f]) == nil and shared or nil)
    local count = 0
    for _, e in ipairs(d.entries) do
      -- Clocks without any date in the merge are compared as clocks, not as UTC.
      if without_zone(e) and any_date then
        count = count + 1
        if zone then
          if e.dated ~= false then
            e.t_ms = e.t_ms - zone * MS_MINUTE
          end
          e.offset_min, e.zone_assumed = zone, true
        end
      end
    end
    -- Media left as written is counted by the view; a row of its own is for the logs.
    if count > 0 and (zone or (any_zone and not d.format.media)) then
      logs[#logs + 1] =
        { file = f, offset_min = zone, by = given and "given" or zone and "assumed" or "none" }
    end
  end
  if #logs == 0 then
    return nil
  end
  local offsets = {}
  for off in pairs(all) do
    offsets[#offsets + 1] = off
  end
  table.sort(offsets)
  return { logs = logs, offsets = offsets }
end

--- `+01:00`, `-05:30`; 0 is `UTC`.
---@param min integer
---@return string
function M.offset_text(min)
  if min == 0 then
    return "UTC"
  end
  local abs = math.abs(min)
  return ("%s%02d:%02d"):format(min < 0 and "-" or "+", math.floor(abs / 60), abs % 60)
end

---@type table<string, { head: string, read: string, given: string, assumed: string, others: string }>
local ZONE_WORDS = {
  en = {
    head = "no zone written: ",
    read = "%s read as %s",
    given = " (given)",
    assumed = " (assumed)",
    others = " (the other logs write %s)",
  },
  de = {
    head = "nicht angegeben: ",
    read = "%s gelesen als %s",
    given = " (vorgegeben)",
    assumed = " (angenommen)",
    others = " (die übrigen Logs schreiben %s)",
  },
}

--- Which logs of a merge write no zone and how they were read, as one sentence:
--- `no zone written: Agent read as +01:00 (assumed)`. nil when there is nothing to say.
---@param doc Lib.Logview.Doc  a merged doc
---@param lang? "en"|"de"  default "en"
---@return string|nil
function M.zone_text(doc, lang)
  local info = doc.zoneless
  if not (info and doc.files) then
    return nil
  end
  local words = ZONE_WORDS[lang or "en"]
  local groups, by_key = {}, {}
  for _, l in ipairs(info.logs) do
    local key = l.by .. ":" .. (l.offset_min or "")
    if not by_key[key] then
      by_key[key] = { log = l, tags = {} }
      groups[#groups + 1] = by_key[key]
    end
    local tags = by_key[key].tags
    tags[#tags + 1] = doc.files[l.file].tag
  end
  local parts = {}
  for i, g in ipairs(groups) do
    local why = words[g.log.by]
    if not why then
      local offsets = {}
      for k, off in ipairs(info.offsets) do
        offsets[k] = M.offset_text(off)
      end
      why = words.others:format(#offsets > 0 and table.concat(offsets, ", ") or "UTC")
    end
    parts[i] = words.read:format(table.concat(g.tags, ", "), M.offset_text(g.log.offset_min or 0))
      .. why
  end
  return words.head .. table.concat(parts, "; ")
end

--- An offset as a user types it: `+01:00`, `+0100`, `+1`, `-5:30`, `utc`, `z`.
---@param text string
---@return integer|nil minutes
local function read_offset(text)
  local low = text:lower()
  if low == "utc" or low == "z" then
    return 0
  end
  local sign, h, m = text:match("^([+-])(%d%d?):?(%d%d)$")
  if not sign or (#h == 1 and not text:find(":", 1, true)) then
    sign, h = text:match("^([+-])(%d%d?)$")
    m = "0"
  end
  if not sign then
    return nil
  end
  local hours, minutes = tonumber(h), tonumber(m)
  ---@cast hours integer
  ---@cast minutes integer
  -- The offsets in use end at +14:00 and -12:00.
  if hours > 14 or minutes > 59 then
    return nil
  end
  return (hours * 60 + minutes) * (sign == "-" and -1 or 1)
end

--- The zones of a merge from a text: `<log>=<offset>` with commas between, or one
--- `<offset>` for every log without a zone. A log is named by its tag, its file name
--- or a part of it that no other log has, in any case.
---@param text string
---@param docs Lib.Logview.Doc[]  the logs of the merge
---@return Lib.Logview.Zones|nil zones
---@return string|nil err  one sentence
function M.parse_zones(text, docs)
  local paths, names = {}, {}
  local dated = false
  for i, d in ipairs(docs) do
    paths[i] = d.path
    names[i] = require("lib.lua.logview.archive").inner_name(d.path):lower()
    for _, e in ipairs(d.entries) do
      dated = dated or (e.t_ms ~= nil and e.dated ~= false)
    end
  end
  if not dated then
    return nil, "no log has a date, a zone would change nothing"
  end
  local tags = M.tags(paths)

  --- The logs `name` means: an exact name before a part of one.
  ---@param name string
  ---@return integer[]
  local function meant(name)
    local want, exact, part = name:lower(), {}, {}
    for i, full in ipairs(names) do
      if want == full or want == stem(full) or want == tags[i]:lower() then
        exact[#exact + 1] = i
      elseif full:find(want, 1, true) then
        part[#part + 1] = i
      end
    end
    return #exact > 0 and exact or part
  end

  local zones, any = {}, false
  for item in (text .. ","):gmatch("([^,]*),") do
    item = item:match("^%s*(.-)%s*$")
    if item ~= "" then
      local name, off_text = item:match("^(.-)%s*=%s*([^=]*)$")
      local off = read_offset(off_text or item)
      if not off then
        return nil, ("not a zone: %s (+01:00, -05:30, utc)"):format(off_text or item)
      end
      if name == "" then
        return nil, ("no log named before =%s"):format(off_text)
      end
      any = true
      if not name then
        zones["*"] = off
      else
        local hits = meant(name)
        if #hits == 0 then
          return nil, ("no log of the merge is named %s"):format(name)
        end
        if #hits > 1 then
          local which = {}
          for k, i in ipairs(hits) do
            which[k] = tags[i]
          end
          return nil, ("%s names several logs: %s"):format(name, table.concat(which, ", "))
        end
        local d, open = docs[hits[1]], false
        for _, e in ipairs(d.entries) do
          open = open or without_zone(e)
        end
        if not open then
          return nil, ("%s has no time without a zone"):format(tags[hits[1]])
        end
        zones[d.path] = off
      end
    end
  end
  if not any then
    return nil, "no zone given (+01:00, or <log>=+01:00)"
  end
  return zones
end

--- Put the undated entries of `docs` on the day of the earliest dated entry
--- (1970-01-01 without one), each log's clock on its own: a jump back by more
--- than 12 hours is the next day. A log read on a zone (`place_zoneless`) is put on
--- the day that entry had there. Idempotent: `t_ms` follows `clock_ms` anew.
---@param docs Lib.Logview.Doc[]
---@return Lib.Logview.Undated|nil
function M.place_undated(docs)
  local earliest
  for _, d in ipairs(docs) do
    for _, e in ipairs(d.entries) do
      if e.t_ms and e.dated ~= false and (not earliest or e.t_ms < earliest) then
        earliest = e.t_ms
      end
    end
  end
  local day0
  local files, count = {}, 0
  for f, d in ipairs(docs) do
    local day, prev, here = 0, nil, 0
    for _, e in ipairs(d.entries) do
      if e.dated == false and e.clock_ms then
        local shift = earliest and e.zone_assumed and e.offset_min * MS_MINUTE or 0
        if here == 0 then
          day = earliest and math.floor((earliest + shift) / MS_DAY) * MS_DAY or 0
          day0 = day0 or day
        end
        if prev and e.clock_ms < prev - MS_WRAP then
          day = day + MS_DAY
        end
        prev = e.clock_ms
        e.t_ms = day + e.clock_ms - shift
        here = here + 1
      end
    end
    if here > 0 then
      files[#files + 1] = f
      count = count + here
    end
  end
  if count == 0 then
    return nil
  end
  return { day_ms = day0, dated = earliest ~= nil, files = files, entries = count }
end

--- A log read alone whose times have no date (`ToscaModuleLogs.txt`): its
--- clock put on a day the same way a merge does (`place_undated`), so the
--- reading copy gets distances, gaps, relative time, a time range and a
--- timeline. Without a dated entry the day is 1970-01-01, which is never
--- shown: `range` and `timeline` show the clock alone when every
--- timed entry is undated. Sets and returns `doc.undated` (nil when every
--- time has a date); a merged doc is left as it is.
---@param doc Lib.Logview.Doc
---@return Lib.Logview.Undated|nil
function M.place_alone(doc)
  if doc.files then
    return doc.undated
  end
  forget_zones({ doc })
  doc.undated = M.place_undated({ doc })
  return doc.undated
end

--- Merge parsed docs into one, entries by time.
---@param docs Lib.Logview.Doc[]  at least one
---@param opts? { zones?: Lib.Logview.Zones }  the zone of logs that write none (`parse_zones`)
---@return Lib.Logview.Doc
function M.build(docs, opts)
  local paths, labels, seen_label = {}, {}, {}
  local has_levels, known = true, false
  local lines, bytes = 0, 0
  for i, d in ipairs(docs) do
    paths[i] = d.path
    local label = d.known and d.format.label or "unknown format"
    if not seen_label[label] then
      seen_label[label] = true
      labels[#labels + 1] = label
    end
    -- Screenshots and transcripts have no levels; they do not take the logs' away.
    if not d.format.media then
      has_levels = has_levels and d.format.has_levels == true
    end
    known = known or d.known
    lines = lines + d.lines
    bytes = bytes + d.bytes
  end
  local tags = M.tags(paths)
  local zoneless = M.place_zoneless(docs, opts and opts.zones)
  local undated = M.place_undated(docs)

  -- Sort keys: the time, else the time of the entry before it in the same file
  -- (the start of time for a file that opens without one), then file and position.
  local items = {}
  for f, d in ipairs(docs) do
    local last = -math.huge
    for k, e in ipairs(d.entries) do
      e.file = f
      if e.t_ms then
        last = e.t_ms
      end
      items[#items + 1] = { t = last, f = f, k = k, e = e }
    end
  end
  table.sort(items, function(a, b)
    if a.t ~= b.t then
      return a.t < b.t
    end
    if a.f ~= b.f then
      return a.f < b.f
    end
    return a.k < b.k
  end)
  local entries = {}
  for i, it in ipairs(items) do
    entries[i] = it.e
  end

  local files = {}
  for i, d in ipairs(docs) do
    files[i] = {
      path = d.path,
      tag = tags[i],
      format = d.format,
      known = d.known,
      lines = d.lines,
      entries = #d.entries,
    }
  end
  local first = docs[1].path
  local dir = first:match("^(.*)[/\\][^/\\]*$") or "."
  local names = {}
  for i, p in ipairs(paths) do
    names[i] = p:match("[^/\\]+$") or p
  end
  return {
    -- Not a file: the key the reading copy is found again by, in the first log's
    -- folder (an export files it in the case that folder belongs to).
    path = ("%s/merge(%s)"):format(dir, table.concat(names, "+")),
    format = {
      id = "merge",
      label = ("%d logs merged: %s"):format(#docs, table.concat(labels, ", ")),
      has_levels = has_levels,
      detect = function()
        return 0
      end,
      is_start = function()
        return false
      end,
      parse = function(raw)
        return { src = raw.src, src_end = raw.src_end, kind = "", text = raw.head }
      end,
    },
    known = known,
    lines = lines,
    bytes = bytes,
    entries = entries,
    files = files,
    undated = undated,
    zoneless = zoneless,
  }
end

return M
