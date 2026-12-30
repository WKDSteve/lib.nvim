---@module 'lib.lua.logview.export'
--- The reading copy as Markdown: what `:Case log export` writes into the case and
--- what the live view in mdview.nvim shows.
---
--- One document shape for both: a head (file, format, time span, counts), the
--- errors and warnings as a list, then every entry as one list item -- time,
--- kind, summary and its original line -- with the body of each entry that is
--- unfolded in the reading copy as a fenced block below it. What is folded in
--- Neovim stays folded here: the export is what the reading copy shows. That
--- goes for repeats too: a folded run or block is one item `×N (from – to)`, the
--- head names the largest, the error and warning counts still count every entry.
---
--- Pure: no `vim.api`. Links are optional: the live view links each entry as
--- `entry/<n>` (mdview hands a click back), a file in the case links nothing.

local collapse = require("lib.lua.logview.collapse")

local M = {}

--- Markdown's inline specials, escaped so a log line stays text (a `*` in a
--- stack trace, a `<tag>` of a page source, a `|` of a pipe-separated log).
---@param text string
---@return string
function M.escape(text)
  return (text:gsub("[\r\n]+", " "):gsub("([\\`*_%[%]<>|#~])", "\\%1"))
end

---@class Lib.Logview.ExportOpts
---@field links? boolean  link every entry as `entry/<n>` (the live view)
---@field bodies? table<integer, string[]>  entry index -> the rows its unfolded body shows
---@field title? string  replaces the file name as the heading
---@field name_only? boolean  name the file, not its path (text that leaves the machine: the path holds the user profile and the case folder)
---@field items? Lib.Logview.ExportItem[]  what the reading copy shows, in order (default: every entry)
---@field time? fun(e: Lib.Logview.Entry): string  the time as the reading copy shows it (default `e.time`)
---@field tz? string  the time mode, named in the head when it is not "original"
---@field filter? string  the filter stack in one line, named in the head
---@field shown? integer  entries that pass the filter
---@field tag? fun(e: Lib.Logview.Entry): string|nil  the log an entry comes from (merged view)
---@field fold? boolean  without `items`: fold runs and blocks as the reading copy starts out (`collapse.fold`)
---@field timeline? Lib.Logview.Timeline  a timeline to show after the head (`timeline`)
---@field timeline_variant? "table"|"mermaid"  as a table (default; with `links`, a column links `range/<from>/<to>`) or a Mermaid chart

--- One row of the list of entries: an entry by its doc position, or a gap.
---@class Lib.Logview.ExportItem
---@field i? integer  position in `doc.entries`
---@field gap? integer  milliseconds without an entry
---@field n? integer  entries the item stands for (a folded run or block: `i .. i+n-1`)
---@field e? Lib.Logview.Entry  the folded entry as the reading copy shows it (with `rep`)

local LEVEL_WORD = { error = "Fehler", fatal = "Fehler", warn = "Warnung" }

---@param e Lib.Logview.Entry
---@param i integer
---@param opts Lib.Logview.ExportOpts
---@return string
local function entry_item(e, i, opts)
  local parts = {}
  local t = opts.time and opts.time(e) or e.time
  if t and t ~= "" then
    parts[#parts + 1] = "`" .. t .. "`"
  end
  local tag = opts.tag and opts.tag(e)
  if tag then
    parts[#parts + 1] = "[" .. M.escape(tag) .. "]"
  end
  if e.kind ~= "" then
    parts[#parts + 1] = "**" .. M.escape(e.kind) .. "**"
  end
  if e.rep then
    parts[#parts + 1] = "_" .. M.escape(collapse.label(e.rep)) .. "_"
  end
  local text = M.escape(e.text)
  if e.level and LEVEL_WORD[e.level] then
    text = ("**%s:** %s"):format(LEVEL_WORD[e.level], text)
  end
  parts[#parts + 1] = text
  if e.note then
    parts[#parts + 1] = "_(" .. M.escape(e.note) .. ")_"
  end
  local where = (tag and (M.escape(tag) .. " ") or "") .. ("Z. %d"):format(e.src)
  parts[#parts + 1] = opts.links and ("[%s](entry/%d)"):format(where, i) or ("(%s)"):format(where)
  return "- " .. table.concat(parts, " ")
end

--- `text` cut to at most `max` bytes, not inside a UTF-8 character, `…` when cut.
---@param text string
---@param max integer
---@return string
function M.cut(text, max)
  if #text <= max then
    return text
  end
  local stop = max
  -- 0x80-0xBF continue a character: stop before the byte that starts it.
  while
    stop > 0
    and text:byte(stop + 1)
    and text:byte(stop + 1) >= 0x80
    and text:byte(stop + 1) < 0xC0
  do
    stop = stop - 1
  end
  return text:sub(1, stop) .. "…"
end

--- A fence that the body cannot close: one backtick more than its longest run.
---@param lines string[]
---@return string
local function fence_for(lines)
  local longest = 2
  for _, l in ipairs(lines) do
    for run in l:gmatch("`+") do
      if #run > longest then
        longest = #run
      end
    end
  end
  return string.rep("`", longest + 1)
end

--- `14 min`, `2 h 5 min`: a gap's length.
---@param ms integer
---@return string
local function gap_text(ms)
  return (require("lib.lua.time.parse").delta(ms):gsub("^[+-]", ""))
end

--- The whole document.
---@param doc Lib.Logview.Doc
---@param opts? Lib.Logview.ExportOpts
---@return string[]
function M.document(doc, opts)
  opts = opts or {}
  local name = doc.path:match("[^/\\]+$") or doc.path
  local out = { "# " .. M.escape(opts.title or name), "" }

  local first, last
  -- Items with an error / a warning among their entries, and the entries counted.
  local errors, warnings, n_errors, n_warnings = {}, {}, 0, 0
  local items = opts.items
  if not items then
    items = {}
    if opts.fold then
      local pos = 1
      for k, e in ipairs((collapse.fold(doc.entries))) do
        items[k] = e.rep and { i = pos, n = e.rep.n, e = e } or { i = pos }
        pos = pos + (e.rep and e.rep.n or 1)
      end
    else
      for i = 1, #doc.entries do
        items[i] = { i = i }
      end
    end
  end
  local time_of = opts.time or function(e)
    return e.time
  end
  local folded, rows = {}, 0
  for _, it in ipairs(items) do
    local i = it.i
    local has_error, has_warn = false, false
    for m = i or 1, i and (i + (it.n or 1) - 1) or 0 do
      local e = doc.entries[m]
      local t = e and time_of(e)
      if t and t ~= "" then
        first = first or t
        last = t
      end
      if e and (e.level == "error" or e.level == "fatal") then
        n_errors, has_error = n_errors + 1, true
      elseif e and e.level == "warn" then
        n_warnings, has_warn = n_warnings + 1, true
      end
    end
    if has_error then
      errors[#errors + 1] = it
    elseif has_warn then
      warnings[#warnings + 1] = it
    end
    if it.e and it.e.rep then
      folded[#folded + 1] = it
    end
    if i then
      rows = rows + 1
    end
  end

  --- The entry an item shows: the folded one, or the doc's.
  ---@param it Lib.Logview.ExportItem
  ---@return Lib.Logview.Entry|nil
  local function shown_of(it)
    return it.e or (it.i and doc.entries[it.i])
  end

  out[#out + 1] = "| | |"
  out[#out + 1] = "| --- | --- |"
  local function named(path)
    local p = opts.name_only and (path:match("[^/\\]+$") or path) or path
    return "`" .. p:gsub("|", "\\|") .. "`"
  end
  if doc.files then
    local list = {}
    for k, f in ipairs(doc.files) do
      list[k] = ("%s %s"):format(M.escape(f.tag), named(f.path))
    end
    out[#out + 1] = ("| Dateien | %s |"):format(table.concat(list, ", "))
  else
    out[#out + 1] = ("| Datei | %s |"):format(named(doc.path))
  end
  out[#out + 1] = ("| Format | %s |"):format(
    doc.known and M.escape(doc.format.label) or "unbekannt (Zeile für Zeile)"
  )
  local zones = require("lib.lua.logview.merge").zone_text(doc, "de")
  if zones then
    out[#out + 1] = ("| Zeitzone | %s |"):format(M.escape(zones))
  end
  for _, f in ipairs(doc.header or {}) do
    out[#out + 1] = ("| %s | %s |"):format(M.escape(f.key), M.escape(f.value))
  end
  out[#out + 1] = ("| Umfang | %d Zeilen → %d %s%s |"):format(
    doc.lines,
    #doc.entries,
    doc.report and "Abschnitte" or "Einträge",
    #folded > 0 and (" → %d Zeilen gefaltet"):format(rows) or ""
  )
  if #folded > 0 then
    -- The largest repeats first: what a reader (or the AI) should not count by hand.
    local top = {}
    for k, it in ipairs(folded) do
      top[k] = it
    end
    table.sort(top, function(a, b)
      if a.n ~= b.n then
        return (a.n or 0) > (b.n or 0)
      end
      return a.i < b.i
    end)
    local list = {}
    for k = 1, math.min(3, #top) do
      local e = top[k].e --[[@as Lib.Logview.Entry]]
      -- A merged view: the line is one of the entry's own log, named as in the list.
      local tag = opts.tag and opts.tag(e)
      list[k] = ("%s %s (%sZ. %d)"):format(
        M.escape((collapse.label(e.rep):gsub(" %(.*$", ""))),
        M.escape(M.cut(e.text, 60)),
        tag and (M.escape(tag) .. " ") or "",
        e.src
      )
    end
    out[#out + 1] = ("| Wiederholungen | %s |"):format(table.concat(list, "; "))
  end
  if opts.filter and opts.filter ~= "" then
    out[#out + 1] = ("| Filter | %s (%d von %d Einträgen) |"):format(
      M.escape(opts.filter),
      opts.shown or 0,
      #doc.entries
    )
  end
  if first then
    out[#out + 1] = ("| Zeitraum | %s – %s |"):format(first, last)
  end
  local TZ = { utc = "UTC", relative = "seit dem ersten Eintrag" }
  if opts.tz and TZ[opts.tz] then
    out[#out + 1] = ("| Zeit | %s |"):format(TZ[opts.tz])
  end
  out[#out + 1] = ("| Fehler / Warnungen | %d / %d |"):format(n_errors, n_warnings)
  out[#out + 1] = ""

  if opts.timeline then
    local timeline = require("lib.lua.logview.timeline")
    local section = opts.timeline_variant == "mermaid"
        and timeline.mermaid(opts.timeline, { title = name, heading = "## Zeitstrahl" })
      or timeline.markdown(opts.timeline, { links = opts.links })
    for _, l in ipairs(section) do
      out[#out + 1] = l
    end
    if out[#out] ~= "" then
      out[#out + 1] = ""
    end
  end

  if #errors + #warnings > 0 then
    out[#out + 1] = "## Fehler und Warnungen"
    out[#out + 1] = ""
    local both = {}
    for _, it in ipairs(errors) do
      both[#both + 1] = it
    end
    for _, it in ipairs(warnings) do
      both[#both + 1] = it
    end
    table.sort(both, function(a, b)
      return a.i < b.i
    end)
    for _, it in ipairs(both) do
      out[#out + 1] = entry_item(shown_of(it) --[[@as Lib.Logview.Entry]], it.i, opts)
    end
    out[#out + 1] = ""
  end

  out[#out + 1] = doc.report and "## Abschnitte" or "## Einträge"
  out[#out + 1] = ""
  local bodies = opts.bodies or {}
  for _, it in ipairs(items) do
    local i = it.i
    local e = shown_of(it)
    if it.gap then
      out[#out + 1] = ("- _── %s ohne Eintrag ──_"):format(gap_text(it.gap))
    end
    if e and i then
      out[#out + 1] = entry_item(e, i, opts)
    end
    local body = i and bodies[i]
    if body and #body > 0 then
      -- Inside a list item a fenced block is indented to the item's text (2 spaces).
      local fence = fence_for(body)
      out[#out + 1] = ""
      out[#out + 1] = "  " .. fence .. "text"
      for _, l in ipairs(body) do
        out[#out + 1] = "  " .. l
      end
      out[#out + 1] = "  " .. fence
      out[#out + 1] = ""
    end
  end
  return out
end

return M
