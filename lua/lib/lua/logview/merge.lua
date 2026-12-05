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

local MS_DAY = 24 * 60 * 60 * 1000
--- A clock that goes back by more than this has passed midnight.
local MS_WRAP = 12 * 60 * 60 * 1000

--- Put the undated entries of `docs` on the day of the earliest dated entry
--- (1970-01-01 without one), each log's clock on its own: a jump back by more
--- than 12 hours is the next day. Idempotent: `t_ms` follows `clock_ms` anew.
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
  local day0 = earliest and math.floor(earliest / MS_DAY) * MS_DAY or 0
  local files, count = {}, 0
  for f, d in ipairs(docs) do
    local day, prev, here = day0, nil, 0
    for _, e in ipairs(d.entries) do
      if e.dated == false and e.clock_ms then
        if prev and e.clock_ms < prev - MS_WRAP then
          day = day + MS_DAY
        end
        prev = e.clock_ms
        e.t_ms = day + e.clock_ms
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
  doc.undated = M.place_undated({ doc })
  return doc.undated
end

--- Merge parsed docs into one, entries by time.
---@param docs Lib.Logview.Doc[]  at least one
---@return Lib.Logview.Doc
function M.build(docs)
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
  }
end

return M
