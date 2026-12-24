---@module 'lib.lua.logview.collapse'
--- Repeated entries in a row become one: a service that writes the same
--- heartbeat every minute shows one row `×1440 (00:00:03 – 23:59:11)` instead
--- of 1440.
---
--- Two entries repeat each other when they agree after normalising: level,
--- kind, source, text and body with every word that holds a digit (numbers,
--- GUIDs, request ids, times, ports) replaced by `#`. Only neighbours are
--- compared (decision 2026-11-17): an entry that differs ends the run and stays
--- visible on its own, and alternating sequences (A B A B) are left alone.
---
--- Over the runs, `M.blocks` folds a sequence that repeats as a whole: a
--- heartbeat every minute and a burst of five messages every hour (`A×60 B C D E
--- F`, 24 times) becomes one row `×24 block of 6 (00:00:03 – 23:59:11)`.
---
--- Linear: every entry is normalised once into a key, a run is a stretch of
--- equal keys, a block is found among at most `MAX_PERIOD` periods per position.
--- Pure Lua; JSON bodies are keyed by `json.encode` (sorted keys: equal
--- bodies, equal keys).

local json = require("lib.lua.logview.json")

local M = {}

--- Characters of an entry's body that go into its key. A page source or a long
--- stack trace differs early if it differs at all; the cap keeps a 300 kB dump
--- from being normalised just to be compared with its neighbour (SEC-32).
M.MAX_BODY = 20000

--- `text` with every word that holds a digit replaced by `#`. A word is a run of
--- letters, digits and `_-.:/`: `09:19:51.215`, `0HNOL17KH99UG:00000001`, a GUID
--- or a port each become one `#`. A 12-hour clock's `AM`/`PM` right after a masked
--- word goes with it (`10:00:00 AM` and `1:00:00 PM` are both `#`): a job that
--- names its last and next run would else change its key at noon. Two `gsub`s
--- over the text, no backtracking.
---@param text string
---@return string
function M.normalize(text)
  local masked = text:gsub("[%w_%-%.:/]+", function(word)
    if word:find("%d") then
      return "#"
    end
  end)
  return (masked:gsub("# [AaPp][Mm]%f[^%w]", "#"))
end

--- The body's contribution to the key.
---@param body Lib.Logview.Body[]|nil
---@return string
local function body_key(body)
  if not body then
    return ""
  end
  local parts = {}
  for _, part in ipairs(body) do
    local v = part.value
    local s
    if part.kind == "json" then
      local ok, enc = pcall(json.encode, v)
      s = ok and enc or ""
    elseif part.kind == "pagesource" then
      -- Bounds and ids of a screen are what a page source is about: not normalised.
      s = type(v) == "string" and v:sub(1, M.MAX_BODY) or ""
    elseif part.kind == "stack" or part.kind == "lines" then
      local lines = type(v) == "table" and (v.lines or v) or {}
      local acc, size = {}, 0
      for _, l in ipairs(lines) do
        if size > M.MAX_BODY then
          break
        end
        acc[#acc + 1] = l
        size = size + #l + 1
      end
      s = table.concat(acc, "\n")
    else
      s = ""
    end
    if part.kind ~= "pagesource" then
      s = M.normalize(s:sub(1, M.MAX_BODY))
    end
    parts[#parts + 1] = part.kind .. "\1" .. s
  end
  return table.concat(parts, "\2")
end

--- The key two entries share when one repeats the other.
---@param e Lib.Logview.Entry
---@return string
function M.key(e)
  return table.concat({
    -- A merged view: a run never spans two logs.
    tostring(e.file or ""),
    e.level or "",
    e.kind or "",
    e.source or "",
    M.normalize(e.text or ""),
    body_key(e.body),
  }, "\0")
end

--- Runs of repeated entries folded to their first entry plus `rep`.
---
--- The returned list holds the original entry tables where nothing repeats and a
--- shallow copy with `rep` for each run (the doc's entries are never changed, so
--- the view can switch back to all of them).
---@param entries Lib.Logview.Entry[]
---@return Lib.Logview.Entry[] out
---@return integer runs  how many runs were folded
---@return string[] keys  the key of each entry of `out` (a run: its first entry's)
function M.run(entries)
  local out, runs, out_keys = {}, 0, {}
  local i, n = 1, #entries
  local keys = {}
  local function key_at(k)
    local v = keys[k]
    if not v then
      v = M.key(entries[k])
      keys[k] = v
    end
    return v
  end
  while i <= n do
    local j = i
    local k = key_at(i)
    while j < n and key_at(j + 1) == k do
      j = j + 1
    end
    if j > i then
      local first, last = entries[i], entries[j]
      local copy = {}
      for f, v in pairs(first) do
        copy[f] = v
      end
      local members, src_end = {}, first.src_end
      for m = i, j do
        members[#members + 1] = entries[m].src
        -- interleaved services: an earlier entry may end after a later one
        src_end = math.max(src_end, entries[m].src_end)
      end
      copy.rep = {
        n = j - i + 1,
        first = i,
        t_first = first.t_ms,
        t_last = last.t_ms,
        time_first = first.time,
        time_last = last.time,
        members = members,
      }
      copy.src_end = src_end
      out[#out + 1] = copy
      runs = runs + 1
    else
      out[#out + 1] = entries[i]
    end
    out_keys[#out] = k
    i = j + 1
  end
  return out, runs, out_keys
end

--- Longest pass a block may have, in elements (an entry or a folded run). A
--- service's periodic burst is a handful of messages; the bound keeps the search
--- linear: each position tries at most `MAX_PERIOD` periods (SEC-32).
M.MAX_PERIOD = 12

--- Bytes of the texts of a pass joined into a block's head row.
local MAX_TEXT = 400

local LEVEL_RANK = { trace = 1, debug = 2, info = 3, warn = 4, error = 5, fatal = 6 }

--- How many elements from `i` on repeat the pass `i .. i+p-1`, in whole passes.
---@param ids integer[]
---@param i integer
---@param p integer
---@return integer passes
local function passes_at(ids, i, p)
  local n = #ids
  local j = i + p
  while j <= n and ids[j] == ids[j - p] do
    j = j + 1
  end
  return math.floor((j - i) / p)
end

--- A pass is worth a block when it is more than a plain alternation: three
--- elements or more, or one of them a folded run (a heartbeat between bursts).
--- `A B A B` alone stays as it is. In a merged view a pass stays in one log, as a
--- run does: two services that happen to take turns are not one block.
---@param elems Lib.Logview.Entry[]
---@param i integer
---@param p integer
---@return boolean
local function pass_qualifies(elems, i, p)
  local has_run = false
  for k = i, i + p - 1 do
    if elems[k].file ~= elems[i].file then
      return false
    end
    if elems[k].rep then
      has_run = true
    end
  end
  return p >= 3 or has_run
end

--- The entry standing for a block: the first entry's fields, the texts of one
--- pass, the worst level of the pass, and `rep` spanning every entry it holds.
---@param elems Lib.Logview.Entry[]
---@param first_pos integer[]  doc position of each element
---@param i integer
---@param p integer
---@param passes integer
---@return Lib.Logview.Entry
local function block_entry(elems, first_pos, i, p, passes)
  local last_el = elems[i + p * passes - 1]
  local head = elems[i]
  local copy = {}
  for f, v in pairs(head) do
    copy[f] = v
  end
  local texts, size, level = {}, 0, nil
  local cycle = {}
  for k = i, i + p - 1 do
    local el = elems[k]
    cycle[#cycle + 1] = { pos = first_pos[k], e = el }
    if size < MAX_TEXT then
      local t = el.text or ""
      texts[#texts + 1] = t
      size = size + #t + 3
    end
    if el.level and (LEVEL_RANK[el.level] or 0) > (LEVEL_RANK[level] or 0) then
      level = el.level
    end
  end
  local text = table.concat(texts, " │ ")
  if #text > MAX_TEXT then
    text = text:sub(1, MAX_TEXT) .. "…"
  end
  local members, n, src_end = {}, 0, head.src_end
  for k = i, i + p * passes - 1 do
    local el = elems[k]
    src_end = math.max(src_end, el.src_end)
    if el.rep then
      for _, src in ipairs(el.rep.members) do
        members[#members + 1] = src
      end
      n = n + el.rep.n
    else
      members[#members + 1] = el.src
      n = n + 1
    end
  end
  local t_last = last_el.rep and last_el.rep.t_last or last_el.t_ms
  local time_last = last_el.rep and last_el.rep.time_last or last_el.time
  copy.rep = {
    n = n,
    first = first_pos[i],
    t_first = head.rep and head.rep.t_first or head.t_ms,
    t_last = t_last,
    time_first = head.rep and head.rep.time_first or head.time,
    time_last = time_last,
    members = members,
    passes = passes,
    cycle = cycle,
  }
  copy.text = text
  copy.level = level
  copy.body = nil
  copy.note = nil
  copy.src_end = src_end
  return copy
end

--- Blocks over a list `M.run` folded: a sequence of elements (an entry or a run,
--- a run of `A` equal to `A` alone or another run of `A`) that repeats as a whole,
--- `A×60 B C D E F` every hour, becomes one entry whose `rep` spans all of it
--- (`passes`, and `cycle` = the elements of the first pass with their doc
--- positions). An element that differs ends the block and stays visible; the
--- search goes on after it.
---
--- Greedy and linear: at each position the period covering most elements wins
--- (shortest on a tie), then the scan goes on after the block; without a block it
--- moves one element on. At most `MAX_PERIOD` periods per position.
---@param elems Lib.Logview.Entry[]  output of `M.run`
---@param keys string[]  its keys (third value of `M.run`)
---@return Lib.Logview.Entry[] out
---@return integer blocks  how many blocks were folded
function M.blocks(elems, keys)
  -- Keys as small integers: the comparisons in `passes_at` are then cheap.
  local ids, intern = {}, {}
  for k, key in ipairs(keys) do
    local id = intern[key]
    if not id then
      id = #ids + 1
      intern[key] = id
    end
    ids[k] = id
  end
  local first_pos, pos = {}, 1
  for k, el in ipairs(elems) do
    first_pos[k] = pos
    pos = pos + (el.rep and el.rep.n or 1)
  end
  local out, blocks = {}, 0
  local i, n = 1, #elems
  while i <= n do
    local best_p, best_passes, best_cover = nil, 0, 0
    for p = 2, math.min(M.MAX_PERIOD, math.floor((n - i + 1) / 2)) do
      local passes = passes_at(ids, i, p)
      if passes >= 2 and p * passes > best_cover and pass_qualifies(elems, i, p) then
        best_p, best_passes, best_cover = p, passes, p * passes
      end
    end
    if best_p then
      out[#out + 1] = block_entry(elems, first_pos, i, best_p, best_passes)
      blocks = blocks + 1
      i = i + best_cover
    else
      out[#out + 1] = elems[i]
      i = i + 1
    end
  end
  return out, blocks
end

--- Runs folded, then blocks over them: what the reading copy shows while `gr` is off.
---@param entries Lib.Logview.Entry[]
---@return Lib.Logview.Entry[] out
---@return integer runs
---@return integer blocks
function M.fold(entries)
  local runs_out, runs, keys = M.run(entries)
  local out, blocks = M.blocks(runs_out, keys)
  return out, runs, blocks
end

--- `×1440 (00:00:03 – 23:59:11)` for a folded run, `×24 block of 6 (…)` for a block.
---@param rep { n: integer, passes?: integer, cycle?: table[], time_first?: string, time_last?: string }
---@return string
function M.label(rep)
  local span = ""
  if rep.time_first and rep.time_last then
    -- Milliseconds say little over a run: seconds are enough to read the span.
    local a = rep.time_first:gsub("%.%d+$", "")
    local b = rep.time_last:gsub("%.%d+$", "")
    span = (" (%s – %s)"):format(a, b)
  end
  if rep.passes then
    return ("×%d block of %d%s"):format(rep.passes, #rep.cycle, span)
  end
  return ("×%d%s"):format(rep.n, span)
end

return M
