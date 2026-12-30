---@module 'lib.nvim.logview.view'
--- The reading copy of a log: a scratch buffer (`filetype=logview` unless the host names another, never written),
--- one row per entry, bodies unfolded on demand.
---
--- The rows come from a `lib.nvim.tree` over the entries; unfolding answers
--- splices that replace just the touched lines (no `foldexpr`, nothing rendered
--- that nobody unfolded). Line 1 is a header; tree row `i` is buffer line `i + 1`.
---
--- Per-buffer state lives in `state[bufnr]` and is dropped on `BufWipeout` (UI-51/52).

require("lib.nvim.logview.@types")

local api = vim.api
local nodes = require("lib.nvim.logview.nodes")
local collapse = require("lib.lua.logview.collapse")
local pagesource = require("lib.lua.logview.pagesource")
local render = require("lib.nvim.logview.render")
local clock = require("lib.nvim.logview.clock")
local filter = require("lib.nvim.logview.filter")
local range = require("lib.lua.logview.range")
local time = require("lib.lua.time.parse")

local F = {}

--- What a plugin brings to its reading copies. Every field has a default, so `create()` alone gives a view
--- that reads any log.
---@class Lib.Logview.View.Host
---@field name? string  the plugin: namespaces (`<name>.logview`) and the key register (default "lib")
---@field notify? string  prefix of the messages (default "[log]")
---@field filetype? string  filetype of the buffer (default "logview")
---@field scheme? string  scheme of the buffer's name, `<scheme>://<path>` (default "logview")
---@field hl? string  prefix of the highlight groups (default "Logview": `LogviewError`, ...)
---@field config? fun(): Lib.Logview.View.Config  the settings, read whenever they are needed
---@field edit? fun(path: string): boolean  open the original file in the current window (default `:edit`)
---@field tier_of? fun(text: string): integer|nil  how strongly a line without a level carries a failure (default `lib.lua.logview.tier.of`)
---@field source? fun(label: string, path: string, src: integer)  a stack frame to its source (default: the original, like `original`)
---@field known? Lib.Logview.View.Known  a catalog of known messages (default: none)
---@field timeline? fun(buf: integer, timeline: Lib.Logview.View.TimelineState): Lib.Logview.Timeline|nil  the timeline of a snapshot
---@field on_changed? fun(buf: integer)  the rows of a reading copy changed
---@field on_first_open? fun(buf: integer)  a reading copy got its buffer
---@field on_close? fun(buf: integer)  the buffer of a reading copy is going (a follower stops what it reads from)
---@field actions? table<string, Lib.Logview.View.HostAction>  more actions, or another key or description for one of the view's
---@field order? string[]  the order of the actions in the help (default: the view's, then the host's by name)
---@field marked_hint? string  said when two entries are marked

---@class Lib.Logview.View.HostAction
---@field default? string|string[]  the key(s)
---@field desc? string
---@field run? fun(buf: integer)

---@class Lib.Logview.View.Known
---@field load fun(): Lib.Logview.View.KnownItem[], string[]  the items and what is wrong with the catalog
---@field match fun(doc: Lib.Logview.Doc, items: Lib.Logview.View.KnownItem[]): Lib.Logview.View.KnownMatch
---@field ref_lines fun(item: Lib.Logview.View.KnownItem): string[]  more lines said at a known entry

---@class Lib.Logview.View.Config
---@field split? "right"|"left"|"above"|"below"
---@field collapse? boolean  runs of repeats folded at first
---@field time_mode? string  "original", "utc" or "relative"
---@field pagesource_mode? string
---@field own_frames? string[]  what marks a stack frame as one's own
---@field delta_ms? integer  the distance to the entry before is shown from here on
---@field gap_minutes? number  a row for every stretch without an entry this long
---@field keys? table  keys by action (`lib.nvim.bindings.keymap`)

---@type Lib.Logview.View.Config
local CONFIG = {
  split = "right",
  collapse = true,
  time_mode = "original",
  pagesource_mode = "labelled",
  own_frames = {},
  delta_ms = 1000,
  gap_minutes = 5,
  keys = {},
}

local NO_KNOWN = {
  load = function()
    return {}, {}
  end,
  match = function()
    return { by_entry = {}, hits = {}, count = 0 }
  end,
  ref_lines = function()
    return {}
  end,
}

--- The host with every default filled in.
---@param given? Lib.Logview.View.Host
---@return Lib.Logview.View.Host
local function resolved(given)
  given = given or {}
  local host = {}
  for k, v in pairs(given) do
    host[k] = v
  end
  host.name = host.name or "lib"
  host.notify = host.notify or "[log]"
  host.filetype = host.filetype or "logview"
  host.scheme = host.scheme or "logview"
  host.hl = host.hl or "Logview"
  local config = given.config
  host.config = function()
    local c = config and config() or nil
    if not c then
      return CONFIG
    end
    return setmetatable({}, {
      __index = function(_, k)
        local v = c[k]
        if v == nil then
          return CONFIG[k]
        end
        return v
      end,
    })
  end
  host.edit = host.edit
    or function(path)
      -- Windows does not read a name that begins with ` & ( ) ; ^ behind a backslash separator: `/` there.
      if require("lib.nvim.cross.platform.is_windows")() then
        path = path:gsub("\\", "/")
      end
      return pcall(require("lib.nvim.buffer.open_literal"), path)
    end
  host.tier_of = host.tier_of or require("lib.lua.logview.tier").of
  host.known = host.known or NO_KNOWN
  host.actions = host.actions or {}
  host.marked_hint = host.marked_hint or "two entries marked"
  return host
end

--- A view of reading copies for one plugin: its own buffers, keys and marks.
---@param given? Lib.Logview.View.Host
---@return table view
function F.create(given)
  local host = resolved(given)
  local notify = require("lib.nvim.notify").create(host.notify)

  --- A highlight group of the view under the host's prefix.
  ---@param group string  as `render` names it (`Logview...`)
  ---@return string
  local function hl(group)
    if host.hl == "Logview" then
      return group
    end
    return host.hl .. group:sub(#"Logview" + 1)
  end

  local M = {}

  local HEADER = 1

  --- `Config.split` -> the command that opens the window.
  local SPLIT = {
    right = "belowright vsplit",
    left = "aboveleft vsplit",
    above = "aboveleft split",
    below = "belowright split",
  }
  local NS = api.nvim_create_namespace(host.name .. ".logview")
  local NS_MARK = api.nvim_create_namespace(host.name .. ".logview.marks")
  local NS_KNOWN = api.nvim_create_namespace(host.name .. ".logview.known")

  --- Entries marked to compare them (`m`), oldest first, at most two, across
  --- every reading copy: a page source of one run against one of another.
  ---@type { buf: integer, i: integer }[]
  local marked = {}

  --- The catalog problems last reported (each list once: the catalog is cached
  --- until its file changes, so the same list comes back for every log opened).
  ---@type string[]|nil
  local reported_problems

  ---@class Lib.Logview.View.State
  ---@field doc Lib.Logview.Doc
  ---@field tree Lib.Tree
  ---@field width integer  digits of the largest original line number
  ---@field mode string  page source mode
  ---@field ps_ids table<any, true>  page source nodes built so far (rebuilt on a mode change)
  ---@field keys table<string, string[]>  the keys bound in the buffer, by action; none for one switched off
  ---@field show_all boolean  repeats shown one by one (`gr`), else folded runs
  ---@field entries Lib.Logview.Entry[]  the entries before the filter (all, or with runs folded)
  ---@field folded Lib.Logview.Entry[]  the entries with runs and blocks folded (computed once)
  ---@field items_all Lib.Logview.View.FilterItem[]  every entry with its doc position
  ---@field items_folded Lib.Logview.View.FilterItem[]  runs and blocks folded (computed once)
  ---@field shown Lib.Logview.View.FilterItem[]  what the tree shows: folded or not, then filtered
  ---@field filter Lib.Logview.View.Filter  the filter stack (`gf`, `gF`, `g0`)
  ---@field range? Lib.Logview.Range  the time range (`gz`), applied before the filter
  ---@field range_at? integer  filter clauses there were when the range was set (`gF` drops the newest)
  ---@field range_stats? Lib.Logview.RangeStats  what the range dropped and kept
  ---@field timeline? Lib.Logview.View.TimelineState  the timeline opened (`gl`): the live view and the export carry it
  ---@field tz string  time mode: "original", "utc" or "relative" (`tz`)
  ---@field base integer|nil  the first time of the doc (zero of "relative")
  ---@field cols Lib.Logview.View.Cols  time and file columns for `render.row`
  ---@field zoneless integer  timed entries whose log writes no zone ("utc" shows them as written)
  ---@field undated integer  entries whose time has no date (`e.dated == false`)
  ---@field badges table<integer, Lib.UI.Statusline.Segment>  status line per window showing the buffer
  ---@field runs integer  folded runs
  ---@field blocks integer  folded blocks (a pass of entries and runs repeated as a whole)
  ---@field run_of table<integer, integer>  doc position of a run member -> its run's first entry
  ---@field ctx Lib.Logview.View.NodeCtx
  ---@field catalog Lib.Logview.View.KnownItem[]  the host's catalog of known messages (`Host.known`)
  ---@field known Lib.Logview.View.KnownMatch  which entries it names

  ---@type table<integer, Lib.Logview.View.State>
  local state = {}

  --- What follows a stream, by buffer (`M.follow`).
  ---@type table<integer, table>
  local followers = {}

  local left_out, left_out_text

  --- A byte count as a reader takes it in: `512 B`, `1.5 MB`.
  ---@param bytes integer
  ---@return string
  local function size_text(bytes)
    if bytes < 1024 then
      return ("%d B"):format(bytes)
    elseif bytes < 1024 * 1024 then
      return ("%.1f kB"):format(bytes / 1024)
    end
    return ("%.1f MB"):format(bytes / (1024 * 1024))
  end

  --- The state of a reading-copy buffer (nil for any other buffer).
  ---@param buf integer
  ---@return Lib.Logview.View.State|nil
  function M.state(buf)
    return state[buf]
  end

  --- The reading copy of a file, if one is open. Found by the file's path, not by the
  --- buffer's name: a host may rename it (a live view
  --- in the browser wants `.md`), and a name lookup (`bufnr()`) is a pattern match that takes
  --- `x.log.1` for `x.log`.
  ---@param path string
  ---@return integer|nil buf
  function M.find(path)
    for buf, s in pairs(state) do
      if s.doc.path == path and api.nvim_buf_is_valid(buf) then
        return buf
      end
    end
    return nil
  end

  ---@class Lib.Logview.View.Snapshot
  ---@field doc Lib.Logview.Doc
  ---@field bodies table<integer, string[]>  doc position -> rows of its unfolded body
  ---@field items Lib.Logview.ExportItem[]  what is shown, in order: entries (a folded run or block as one item with `n` and `e`) and gaps
  ---@field time fun(e: Lib.Logview.Entry): string  the time as the view shows it
  ---@field tz string  the time mode
  ---@field filter string  the filter stack in one line ("" without)
  ---@field shown integer  entries that pass the filter
  ---@field tag? fun(e: Lib.Logview.Entry): string|nil  the file of an entry (merged view)
  ---@field timeline? Lib.Logview.Timeline  the timeline opened with `gl` (`integrations.timeline.EXPORT_COLUMNS` columns)
  ---@field timeline_variant? "table"|"mermaid"  how the export shows it

  --- What the reading copy shows right now, for the export and the live view: the
  --- doc, the entries that pass the filter and the gaps between them, and per
  --- unfolded entry the rows of its body as they read in the buffer (indented by
  --- depth, without the line-number column and the fold marks).
  ---@param buf integer
  ---@return Lib.Logview.View.Snapshot|nil
  function M.snapshot(buf)
    local s = state[buf]
    if not s then
      return nil
    end
    local bodies, current, items = {}, nil, {}
    for i = 1, s.tree:count() do
      local row = s.tree:row(i)
      if row and row.node.kind == "gap" then
        current = nil
        items[#items + 1] = { gap = row.node.data.gap }
      elseif row and row.node.kind == "entry" then
        current = nil
        local pos = tonumber(tostring(row.id):match("^e(%d+)$")) or 0
        -- A folded run or block is one item, as it is one row here.
        local e = row.node.data.entry
        items[#items + 1] = e.rep and { i = pos, n = e.rep.n, e = e } or { i = pos }
        if row.expanded then
          current = {}
          bodies[pos] = current
        end
      elseif row and current then
        local mark = row.expandable and (row.expanded and "- " or "+ ") or "  "
        current[#current + 1] = string.rep("  ", math.max(0, row.depth - 1))
          .. mark
          .. row.node.label
      end
    end
    local tl, tl_variant
    if s.timeline then
      tl = host.timeline and host.timeline(buf, s.timeline) or nil
      tl_variant = tl and s.timeline.variant or nil
    end
    return {
      timeline = tl,
      timeline_variant = tl_variant,
      doc = s.doc,
      bodies = bodies,
      items = items,
      time = s.cols.time,
      tz = s.tz,
      filter = M.filter_text(s),
      shown = M.shown_count(s),
      tag = s.cols.tag,
    }
  end

  --- How many entries of the doc the view shows (a folded run counts its members).
  ---@param s Lib.Logview.View.State
  ---@return integer
  function M.shown_count(s)
    local n = 0
    for _, it in ipairs(s.shown) do
      n = n + (it.e.rep and it.e.rep.n or 1)
    end
    return n
  end

  --- The file an entry comes from: its own in a merged view, else the doc's.
  ---@param doc Lib.Logview.Doc
  ---@param e Lib.Logview.Entry|{ file?: integer }|nil
  ---@return string
  function M.path_of(doc, e)
    -- A screenshot or transcript cue of a merge: its own file.
    if e and e.media then
      return e.media.path
    end
    local f = doc.files and e and e.file and doc.files[e.file]
    return f and f.path or doc.path
  end

  --- The time range in one line: `time 2026-10-30 00:00 – 01:00 (utc)`; "" without.
  ---@param s Lib.Logview.View.State
  ---@return string
  function M.range_text(s)
    local r = s.range
    if not r then
      return ""
    end
    return ("time %s (%s)"):format(range.label(r), r.mode)
  end

  --- Time range and filter stack in one line, for the export's head ("" without either).
  ---@param s Lib.Logview.View.State
  ---@return string
  function M.filter_text(s)
    local parts = {}
    local r = M.range_text(s)
    if r ~= "" then
      parts[#parts + 1] = r
    end
    local f = filter.summary(s.filter.stack)
    if f ~= "" then
      parts[#parts + 1] = f
    end
    return table.concat(parts, " · ")
  end

  --- The text of the status line: format, shown/all entries, time range, filter, time mode.
  ---@param s Lib.Logview.View.State
  ---@return string
  function M.status_text(s)
    local d = s.doc
    local parts = {
      d.known and d.format.label or "unknown format",
      ("%d/%d entries"):format(M.shown_count(s), #d.entries),
    }
    if s.range then
      local kept = s.range_stats and s.range_stats.untimed_kept or 0
      parts[#parts + 1] = M.range_text(s)
        .. (kept > 0 and (" (%d without time kept)"):format(kept) or "")
    end
    local f = filter.summary(s.filter.stack)
    parts[#parts + 1] = f ~= "" and ("filter: " .. f) or "no filter"
    local tz = "time: " .. s.tz
    local notes = {}
    if s.tz == "utc" and s.zoneless > 0 then
      notes[#notes + 1] = ("%d without zone: as written"):format(s.zoneless)
    end
    if s.tz ~= "original" and (s.undated or 0) > 0 then
      -- A merge with a dated log put them on its day (`core.merge`); alone, or
      -- merged with undated logs only, they keep their clock.
      local u = d.undated
      notes[#notes + 1] = (u and u.dated)
          and ("%d without date: on %s"):format(
            s.undated,
            require("lib.lua.time.parse").format(u.day_ms, "datetime"):sub(1, 10)
          )
        or ("%d without date: clock as written"):format(s.undated)
    end
    if #notes > 0 then
      tz = tz .. " (" .. table.concat(notes, ", ") .. ")"
    end
    parts[#parts + 1] = tz
    return " " .. table.concat(parts, " · ")
  end

  --- Write the status line of every window showing `buf`; a window that shows
  --- another buffer by now loses its line.
  ---@param buf integer
  local function status(buf)
    local s = state[buf]
    if not s then
      return
    end
    local text = M.status_text(s)
    for win, badge in pairs(s.badges) do
      if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
        badge.set(text)
      else
        badge.detach()
        s.badges[win] = nil
      end
    end
  end

  --- Give a window showing the reading copy its status line (once per window).
  ---@param buf integer
  ---@param win integer
  local function attach_status(buf, win)
    local s = state[buf]
    if not s or s.badges[win] or not api.nvim_win_is_valid(win) then
      return
    end
    local badge = require("lib.nvim.ui.statusline").attach(win)
    if badge then
      s.badges[win] = badge
      badge.set(M.status_text(s))
    end
  end

  --- Drop the status lines of `buf`: from windows that no longer show it, or all.
  ---@param buf integer
  ---@param all? boolean
  local function detach_status(buf, all)
    local s = state[buf]
    if not s then
      return
    end
    for win, badge in pairs(s.badges) do
      if all or not (api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf) then
        badge.detach()
        s.badges[win] = nil
      end
    end
  end

  --- Tell the host that the rows changed (`Host.on_changed`: a live view that mirrors the buffer).
  ---@param buf integer
  local function changed(buf)
    if host.on_changed then
      host.on_changed(buf)
    end
  end

  --- `3 runs of repeats folded` or `3 runs of repeats, 1 block folded`.
  ---@param s Lib.Logview.View.State
  ---@return string
  local function folded_text(s)
    local runs = ("%d run%s of repeats"):format(s.runs, s.runs == 1 and "" or "s")
    if (s.blocks or 0) == 0 then
      return runs .. " folded"
    end
    return ("%s, %d block%s folded"):format(runs, s.blocks, s.blocks == 1 and "" or "s")
  end

  --- The key hints of the header: the first key of each action as bound, none for one that is off.
  ---@param s Lib.Logview.View.State
  ---@return string  with the blanks before it, "" when all of them are off
  local function key_hints(s)
    local out = {}
    for _, h in ipairs({
      { "toggle", "unfold" },
      { "original", "original" },
      { "next_error", "error" },
      { "help", "keys" },
    }) do
      local lhs = s.keys[h[1]]
      if lhs then
        out[#out + 1] = lhs[1] .. " " .. h[2]
      end
    end
    return #out > 0 and ("   (%s)"):format(table.concat(out, " · ")) or ""
  end

  ---@param s Lib.Logview.View.State
  ---@return string
  local function header(s)
    local d = s.doc
    local name = d.path:match("[^/\\]+$") or d.path
    local fmt = d.known and d.format.label or "unknown format: shown line by line"
    local shown = (#s.entries < #d.entries and not s.filter:is_active() and not s.range)
        and (" → %d rows (%s%s)"):format(
          #s.entries,
          folded_text(s),
          s.keys.repeats and (", %s shows each"):format(s.keys.repeats[1]) or ""
        )
      or ""
    local known = s.known.count > 0
        and (" · %d known%s"):format(
          s.known.count,
          s.keys.next_known and (" (%s)"):format(s.keys.next_known[1]) or ""
        )
      or ""
    -- The file header (versions, log level), once, after the counts: a launcher's
    -- list of components would push them out of a narrow window.
    local file_head = require("lib.lua.logview.header").summary(d.header)
    if file_head ~= "" then
      file_head = " · " .. file_head
    end
    return ("%s · %s · %d lines → %d %s%s%s%s%s"):format(
      name,
      fmt,
      d.lines,
      #d.entries,
      d.report and "sections" or "entries",
      shown,
      known,
      file_head,
      key_hints(s)
    )
  end

  --- The catalog items that name entry `i` of the doc, or -- on the row of a folded
  --- run -- any member of the run.
  ---@param s Lib.Logview.View.State
  ---@param i integer  position in `doc.entries`
  ---@param e? Lib.Logview.Entry  the entry the row shows (a run: its `rep`)
  ---@return integer[]|nil
  local function known_of(s, i, e)
    local by = s.known.by_entry
    if by[i] or not (e and e.rep and not s.show_all) then
      return by[i]
    end
    for m = i + 1, i + e.rep.n - 1 do
      if by[m] then
        return by[m]
      end
    end
    return nil
  end

  --- Mark the rows of entries the catalog names: `⚑` in the sign column, always in
  --- view however long the row is (`wrap` is off), and `known: <title>` at its end.
  ---@param buf integer
  local function draw_known(buf)
    local s = state[buf]
    if not (s and api.nvim_buf_is_valid(buf)) then
      return
    end
    api.nvim_buf_clear_namespace(buf, NS_KNOWN, 0, -1)
    if s.known.count == 0 then
      return
    end
    local done = {}
    for i, ks in pairs(s.known.by_entry) do
      local at = M.row_of_entry(s, i)
      if at and not done[at] then
        done[at] = true
        local item = s.catalog[ks[1]]
        local more = #ks > 1 and (" +%d"):format(#ks - 1) or ""
        api.nvim_buf_set_extmark(buf, NS_KNOWN, at + HEADER - 1, 0, {
          virt_text = {
            { ("  ⚑ known: %s%s"):format(item.title:gsub("%s+", " "), more), hl("LogviewKnown") },
          },
          virt_text_pos = "eol",
          sign_text = "⚑",
          sign_hl_group = hl("LogviewKnown"),
        })
      end
    end
  end

  --- Show the diff marks of `buf` at the end of their entry rows.
  ---@param buf integer
  local function draw_marks(buf)
    local s = state[buf]
    if not (s and api.nvim_buf_is_valid(buf)) then
      return
    end
    api.nvim_buf_clear_namespace(buf, NS_MARK, 0, -1)
    for n, m in ipairs(marked) do
      local at = m.buf == buf and M.row_of_entry(s, m.i)
      if at then
        api.nvim_buf_set_extmark(buf, NS_MARK, at + HEADER - 1, 0, {
          virt_text = { { ("  ◆ diff %d/2"):format(n), hl("LogviewMark") } },
          virt_text_pos = "eol",
        })
      end
    end
  end

  --- Write tree rows `from .. from+count-1` into buffer lines and highlight them.
  ---@param buf integer
  ---@param s Lib.Logview.View.State
  ---@param splice { from: integer, old_count: integer, new_count: integer }
  local function apply(buf, s, splice)
    local lines, all_spans, deltas = {}, {}, {}
    for i = splice.from, splice.from + splice.new_count - 1 do
      local row = s.tree:row(i)
      if row then
        local text, spans = render.row(row, s.width, s.cols)
        lines[#lines + 1] = text
        all_spans[#all_spans + 1] = spans
        deltas[#lines] = row.node.kind == "entry" and row.node.data.delta or nil
      end
    end
    local first = HEADER + splice.from - 1
    -- The marks of the rows that go, before they go (they would collapse onto the
    -- next row), and then of the rows that come.
    api.nvim_buf_clear_namespace(buf, NS, first, first + splice.old_count)
    api.nvim_set_option_value("modifiable", true, { buf = buf })
    api.nvim_buf_set_lines(buf, first, first + splice.old_count, false, lines)
    api.nvim_set_option_value("modifiable", false, { buf = buf })
    api.nvim_buf_clear_namespace(buf, NS, first, first + #lines)
    for i, spans in ipairs(all_spans) do
      local lnum = first + i - 1
      local len = #lines[i]
      if deltas[i] then
        api.nvim_buf_set_extmark(buf, NS, lnum, 0, {
          virt_text = { { "  " .. deltas[i], hl("LogviewDelta") } },
          virt_text_pos = "eol",
        })
      end
      for _, sp in ipairs(spans) do
        local from, to = math.min(sp[1], len), math.min(sp[2], len)
        if to > from then
          api.nvim_buf_set_extmark(buf, NS, lnum, from, { end_col = to, hl_group = hl(sp[3]) })
        end
      end
    end
  end

  ---@param buf integer
  ---@param s Lib.Logview.View.State
  ---@param splices Lib.Tree.Splice[]
  local function apply_all(buf, s, splices)
    for _, sp in ipairs(splices or {}) do
      apply(buf, s, sp)
    end
    if splices and #splices > 0 then
      changed(buf)
    end
    -- A replaced entry row loses its mark; two marks at most, redrawn cheaply.
    if splices and #splices > 0 and #marked > 0 then
      draw_marks(buf)
    end
    if splices and #splices > 0 and s.known.count > 0 then
      draw_known(buf)
    end
  end

  --- Render everything (first open, a rebuild).
  ---@param buf integer
  ---@param s Lib.Logview.View.State
  local function redraw(buf, s)
    -- Replacing every line puts the cursors on line 1: keep the line each window was on.
    local cursors = {}
    for _, w in ipairs(vim.fn.win_findbuf(buf)) do
      cursors[w] = api.nvim_win_get_cursor(w)
    end
    api.nvim_set_option_value("modifiable", true, { buf = buf })
    api.nvim_buf_set_lines(buf, 0, -1, false, { header(s) })
    api.nvim_set_option_value("modifiable", false, { buf = buf })
    api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    api.nvim_buf_set_extmark(
      buf,
      NS,
      0,
      0,
      { end_row = 0, end_col = #header(s), hl_group = hl("LogviewHeader") }
    )
    apply(buf, s, { from = 1, old_count = 0, new_count = s.tree:count() })
    local last = api.nvim_buf_line_count(buf)
    for w, c in pairs(cursors) do
      if api.nvim_win_is_valid(w) then
        api.nvim_win_set_cursor(w, { math.min(c[1], last), 0 })
      end
    end
    changed(buf)
    draw_marks(buf)
    draw_known(buf)
    status(buf)
  end

  --- The tree row under the cursor of the current window (nil on the header).
  ---@return integer|nil index
  ---@return Lib.Tree.Row|nil row
  local function cursor_row(s)
    local i = api.nvim_win_get_cursor(0)[1] - HEADER
    if i < 1 then
      return nil
    end
    return i, s.tree:row(i)
  end

  ---@param buf integer
  ---@param fn fun(s: Lib.Logview.View.State, i: integer, row: Lib.Tree.Row)
  local function on_row(buf, fn)
    local s = state[buf]
    if not s then
      return
    end
    local i, row = cursor_row(s)
    if i and row then
      fn(s, i, row)
    end
  end

  --- The entry row a row belongs to (itself, or the entry above it).
  ---@param s Lib.Logview.View.State
  ---@param i integer
  ---@return integer
  local function entry_row_of(s, i)
    while i > 1 do
      local row = s.tree:row(i)
      if row and row.node.kind == "entry" then
        return i
      end
      i = i - 1
    end
    return 1
  end

  --- Jump from the reading copy to the original file at line `src`, in the
  --- window next to it (the reading copy stays in view).
  ---@param path string
  ---@param src integer
  local function open_original(path, src)
    local here = api.nvim_get_current_win()
    local target
    local prev = vim.fn.win_getid(vim.fn.winnr("#"))
    if prev ~= 0 and prev ~= here and api.nvim_win_is_valid(prev) then
      target = prev
    else
      for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
        if w ~= here and api.nvim_win_get_config(w).relative == "" then
          target = w
          break
        end
      end
    end
    if target then
      api.nvim_set_current_win(target)
    else
      vim.cmd("aboveleft vsplit")
    end
    if not host.edit(path) then
      return
    end
    local last = api.nvim_buf_line_count(0)
    api.nvim_win_set_cursor(0, { math.min(src, last), 0 })
    vim.cmd("normal! zz")
  end

  --- The original log of tree row `i` and the row's line in it: a gap names its
  --- file, else the entry the row belongs to does.
  ---@param s Lib.Logview.View.State
  ---@param i integer
  ---@param row table
  ---@return string path
  ---@return integer src
  local function original_of(s, i, row)
    local data = row.node.data or {}
    local e = data.file and { file = data.file } or data.entry
    if not e then
      local head = s.tree:row(entry_row_of(s, i))
      e = head and head.node.data and head.node.data.entry
    end
    return M.path_of(s.doc, e), data.src or 1
  end

  --- The level an entry counts as for `]e`/`]w`: its own, or -- in a format that
  --- writes none (a raw log, BrowserStack) -- the tier of its text (`logs.TIERS`).
  ---@param s Lib.Logview.View.State
  ---@param e Lib.Logview.Entry
  ---@return string|nil
  local function level_of(s, e)
    if e.level or s.doc.format.has_levels then
      return e.level
    end
    local tier = host.tier_of(e.text)
    return tier == 1 and "error" or tier == 2 and "warn" or nil
  end

  --- Move to the next/previous entry whose level is in `levels`.
  ---@param s Lib.Logview.View.State
  ---@param from integer
  ---@param step 1|-1
  ---@param levels table<string, true>
  ---@param what string
  local function jump_level(s, from, step, levels, what)
    local i = from + step
    while i >= 1 and i <= s.tree:count() do
      local row = s.tree:row(i)
      local e = row and row.node.kind == "entry" and row.node.data.entry
      local level = e and level_of(s, e)
      if level and levels[level] then
        api.nvim_win_set_cursor(0, { i + HEADER, 0 })
        return
      end
      i = i + step
    end
    notify.info(("no %s %s"):format(step > 0 and "further" or "earlier", what))
  end

  M.level_of = level_of

  local ERRORS = { error = true, fatal = true }
  local WARNINGS = { warn = true }

  --- Rebuild every page source node built so far in the new mode -- the folded
  --- ones too, or unfolding one again would show the children of the old mode.
  ---@param buf integer
  ---@param s Lib.Logview.View.State
  local function rebuild_pagesources(buf, s)
    for id in pairs(s.ps_ids) do
      local node = s.tree:node(id)
      local data = node and node.data
      local xml = data and data.pagesource
      if data and xml then
        local src = data.src
        apply_all(buf, s, s.tree:set_children(id, nodes.pagesource_children(id, xml, src, s.mode)))
      end
    end
  end

  --- Move to the next/previous entry that opens or closes a request.
  ---@param s Lib.Logview.View.State
  ---@param from integer
  ---@param step 1|-1
  local function jump_request(s, from, step)
    local i = from + step
    while i >= 1 and i <= s.tree:count() do
      local row = s.tree:row(i)
      local e = row and row.node.kind == "entry" and row.node.data.entry
      if e and (e.dir or e.kind == "REQ" or e.kind == "RESP") then
        api.nvim_win_set_cursor(0, { i + HEADER, 0 })
        return
      end
      i = i + step
    end
    notify.info(("no %s request"):format(step > 0 and "further" or "earlier"))
  end

  --- Move to the next/previous gap row.
  ---@param s Lib.Logview.View.State
  ---@param from integer
  ---@param step 1|-1
  local function jump_gap(s, from, step)
    local i = from + step
    while i >= 1 and i <= s.tree:count() do
      local row = s.tree:row(i)
      if row and row.node.kind == "gap" then
        api.nvim_win_set_cursor(0, { i + HEADER, 0 })
        return
      end
      i = i + step
    end
    notify.info(("no %s gap"):format(step > 0 and "further" or "earlier"))
  end

  --- Move to the next/previous entry the catalog names, and say what it means.
  ---@param s Lib.Logview.View.State
  ---@param from integer
  ---@param step 1|-1
  local function jump_known(s, from, step)
    local i = from + step
    while i >= 1 and i <= s.tree:count() do
      local row = s.tree:row(i)
      local ks ---@type integer[]|nil
      if row and row.node.kind == "entry" and row.node.data then
        local e = row.node.data.entry --[[@as Lib.Logview.Entry?]]
        local pos = e and tonumber(tostring(row.id):match("^e(%d+)$"))
        ks = pos and known_of(s, pos, e) or nil
      end
      if ks then
        api.nvim_win_set_cursor(0, { i + HEADER, 0 })
        local lines = {}
        for _, k in ipairs(ks) do
          local item = s.catalog[k]
          lines[#lines + 1] = ("known: %s [%s]"):format(item.title:gsub("%s+", " "), item.severity)
          if item.explain ~= "" then
            lines[#lines + 1] = item.explain
          end
          if #item.links > 0 then
            lines[#lines + 1] = "see: " .. table.concat(item.links, ", ")
          end
          vim.list_extend(lines, host.known.ref_lines(item))
        end
        notify.info(table.concat(lines, "\n"))
        return
      end
      i = i + step
    end
    notify.info(
      s.known.count == 0 and "no entry of this log is in the catalog of known messages"
        or ("no %s known message"):format(step > 0 and "further" or "earlier")
    )
  end

  --- The entries with their doc positions. Node ids are positions in `doc.entries`
  --- (marks, the picker, the live view and the export address entries by them); a
  --- folded run carries its first entry's and moves the count on by its length.
  ---@param entries Lib.Logview.Entry[]
  ---@return Lib.Logview.View.FilterItem[]
  local function positioned(entries)
    local out, pos = {}, 1
    for k, e in ipairs(entries) do
      out[k] = { pos = pos, e = e }
      pos = pos + (e.rep and e.rep.n or 1)
    end
    return out
  end

  --- The tree over the items the view shows, with a row for each gap between them.
  ---@param items Lib.Logview.View.FilterItem[]
  ---@param ctx Lib.Logview.View.NodeCtx
  ---@return Lib.Tree
  local function build_tree(items, ctx)
    local list = {}
    for k, it in ipairs(items) do
      list[k] = it.e
    end
    local lv = host.config()
    local steps = clock.steps(list, lv.delta_ms, lv.gap_minutes * 60000)
    local children = {}
    local note = ctx.note and ctx.note()
    if note then
      children[1] = { id = "cut", kind = "note", label = note, hl = "LogviewGap", data = {} }
    end
    for k, it in ipairs(items) do
      local step = steps[k]
      if step and step.gap then
        children[#children + 1] = {
          id = "g" .. it.pos,
          kind = "gap",
          label = ("── %s without an entry ──"):format(clock.gap_text(step.gap)),
          hl = "LogviewGap",
          data = { src = it.e.src, gap = step.gap, file = it.e.file },
        }
      end
      local node = nodes.entry(it.pos, it.e, ctx)
      if step and step.delta then
        node.data.delta = step.delta
      end
      children[#children + 1] = node
    end
    return require("lib.nvim.tree").new({
      root = { id = "root", label = "", children = children },
      hide_root = true,
    })
  end

  --- The tree row of entry `i` of the doc: its own row, or -- while repeats are
  --- folded and `i` is a later member of a run -- the run's row.
  ---@param s Lib.Logview.View.State
  ---@param i integer  position in `doc.entries`
  ---@return integer|nil
  function M.row_of_entry(s, i)
    local at = s.tree:row_of("e" .. i)
    if at or s.show_all then
      return at
    end
    local first = s.run_of[i]
    return first and s.tree:row_of("e" .. first) or nil
  end

  ---@class Lib.Logview.View.Action
  ---@field default string|string[]
  ---@field desc string

  local ORDER = {
    "toggle",
    "open",
    "close",
    "close_all",
    "open_all",
    "original",
    "source",
    "next_error",
    "prev_error",
    "next_warn",
    "prev_warn",
    "next_request",
    "prev_request",
    "next_known",
    "prev_known",
    "next_gap",
    "prev_gap",
    "filter",
    "filter_pop",
    "filter_clear",
    "range",
    "tz",
    "repeats",
    "mode",
    "mark",
    "quit",
    "help",
  }

  ---@type table<string, Lib.Logview.View.Action>
  local ACTIONS = {
    toggle = { default = { "<CR>", "za" }, desc = "unfold/fold the entry or node" },
    open = { default = "zo", desc = "unfold" },
    close = { default = "zc", desc = "fold (on a body row: fold its entry)" },
    close_all = { default = "zM", desc = "fold everything" },
    open_all = { default = "zR", desc = "unfold every entry one level" },
    original = { default = "gO", desc = "jump to the original file at this line" },
    source = {
      default = "gP",
      desc = "a stack frame to its source where the host knows one, else the original like gO",
    },
    next_error = { default = "]e", desc = "next error" },
    prev_error = { default = "[e", desc = "previous error" },
    next_warn = { default = "]w", desc = "next warning" },
    prev_warn = { default = "[w", desc = "previous warning" },
    next_request = { default = "]r", desc = "next request (or its response)" },
    prev_request = { default = "[r", desc = "previous request (or its response)" },
    next_known = {
      default = "]k",
      desc = "next known message (catalog: what it means, where seen)",
    },
    prev_known = { default = "[k", desc = "previous known message" },
    next_gap = { default = "]g", desc = "next gap (a stretch without an entry)" },
    prev_gap = { default = "[g", desc = "previous gap" },
    filter = {
      default = "gf",
      desc = "add a filter: level, source, dir, text, corr, json (data.nvim: path: value of the JSON bodies); without pickers.nvim text or json:<term>",
    },
    filter_pop = { default = "gF", desc = "drop the last filter" },
    filter_clear = { default = "g0", desc = "drop every filter and the time range" },
    range = {
      default = "gz",
      desc = "time range: 00:00-01:00, 2026-10-30 23:00-…, +2h/-30m from the cursor, m = between the marks",
    },
    tz = { default = "tz", desc = "time: original → UTC → relative to the first entry" },
    repeats = { default = "gr", desc = "repeats: folded runs ↔ every entry" },
    mode = { default = "gs", desc = "page source: labelled → all → clickable" },
    mark = { default = "m", desc = "mark/unmark the entry, to compare two (two at most)" },
    quit = { default = "q", desc = "close the reading copy" },
    help = { default = "g?", desc = "show these keys" },
  }

  -- What the host adds: an action of its own (key, description, what it runs), or another key or description for
  -- one of the view's.
  do
    local extra = {}
    for name, a in pairs(host.actions) do
      local base = ACTIONS[name]
      if not base then
        extra[#extra + 1] = name
      end
      ACTIONS[name] = {
        default = a.default or (base and base.default) or {},
        desc = a.desc or (base and base.desc) or name,
      }
    end
    table.sort(extra)
    if host.order then
      ORDER = vim.deepcopy(host.order)
    else
      vim.list_extend(ORDER, extra)
    end
  end

  --- Build the tree again from the entries (all or folded) through the filter; the
  --- cursor stays on the entry it was on, or on the last shown one before it.
  ---@param buf integer
  ---@param s Lib.Logview.View.State
  local function rebuild(buf, s)
    local pos
    local win = vim.fn.bufwinid(buf)
    if win ~= -1 then
      local i = api.nvim_win_get_cursor(win)[1] - HEADER
      if i >= 1 then
        pos = M.entry_index(s, i)
      end
    end
    s.entries = s.show_all and s.doc.entries or s.folded
    local items = s.show_all and s.items_all or s.items_folded
    s.range_stats = nil
    if s.range then
      items, s.range_stats = range.apply(items, s.range, s.base)
    end
    s.shown = s.filter:apply(items)
    s.ps_ids = {}
    s.tree = build_tree(s.shown, s.ctx)
    redraw(buf, s)
    if pos and win ~= -1 then
      -- The last shown entry at or before it: a run starts at its first member.
      local target
      for _, it in ipairs(s.shown) do
        if it.pos > pos then
          break
        end
        target = it.pos
      end
      local at = target and M.row_of_entry(s, target) or 1
      api.nvim_win_set_cursor(win, { math.min(at + HEADER, api.nvim_buf_line_count(buf)), 0 })
    end
  end

  --- Switch between folded runs of repeats and every entry; the cursor stays on the
  --- entry it was on (or the run that holds it).
  ---@param buf integer
  ---@param s Lib.Logview.View.State
  local function toggle_repeats(buf, s)
    s.show_all = not s.show_all
    rebuild(buf, s)
    notify.info(s.show_all and "repeats: every entry" or ("repeats: %s"):format(folded_text(s)))
  end

  ---@param buf integer
  ---@return table<string, fun()>
  local function handlers(buf)
    local out = {
      toggle = function()
        on_row(buf, function(s, i, row)
          if row.expandable then
            apply_all(buf, s, s.tree:toggle(row.id))
          end
          api.nvim_win_set_cursor(0, { i + HEADER, 0 })
        end)
      end,
      open = function()
        on_row(buf, function(s, _, row)
          if row.expandable then
            apply_all(buf, s, s.tree:expand(row.id))
          end
        end)
      end,
      close = function()
        on_row(buf, function(s, _, row)
          local id = row.id
          if not (row.expandable and row.expanded) then
            id = s.tree:parent(row.id) or row.id
          end
          apply_all(buf, s, s.tree:collapse(id))
          local at = s.tree:row_of(id)
          if at then
            api.nvim_win_set_cursor(0, { at + HEADER, 0 })
          end
        end)
      end,
      close_all = function()
        local s = state[buf]
        if s then
          apply_all(buf, s, s.tree:collapse_all())
        end
      end,
      open_all = function()
        local s = state[buf]
        if not s then
          return
        end
        s.tree:set_depth(1)
        redraw(buf, s)
      end,
      original = function()
        on_row(buf, function(s, i, row)
          if followers[buf] then
            return notify.info("a followed stream has no original file")
          end
          local path, src = original_of(s, i, row)
          open_original(path, src)
        end)
      end,
      source = function()
        on_row(buf, function(s, i, row)
          local path, src = original_of(s, i, row)
          if followers[buf] and not host.source then
            return notify.info("a followed stream has no original file")
          end
          if host.source then
            host.source(row.node.label or "", path, src)
          else
            open_original(path, src)
          end
        end)
      end,
      next_error = function()
        on_row(buf, function(s, i)
          jump_level(s, i, 1, ERRORS, "error")
        end)
      end,
      prev_error = function()
        on_row(buf, function(s, i)
          jump_level(s, entry_row_of(s, i), -1, ERRORS, "error")
        end)
      end,
      next_warn = function()
        on_row(buf, function(s, i)
          jump_level(s, i, 1, WARNINGS, "warning")
        end)
      end,
      prev_warn = function()
        on_row(buf, function(s, i)
          jump_level(s, entry_row_of(s, i), -1, WARNINGS, "warning")
        end)
      end,
      next_request = function()
        on_row(buf, function(s, i)
          jump_request(s, i, 1)
        end)
      end,
      prev_request = function()
        on_row(buf, function(s, i)
          jump_request(s, entry_row_of(s, i), -1)
        end)
      end,
      next_known = function()
        on_row(buf, function(s, i)
          jump_known(s, i, 1)
        end)
      end,
      prev_known = function()
        on_row(buf, function(s, i)
          jump_known(s, entry_row_of(s, i), -1)
        end)
      end,
      repeats = function()
        local s = state[buf]
        if s then
          toggle_repeats(buf, s)
        end
      end,
      next_gap = function()
        on_row(buf, function(s, i)
          jump_gap(s, i, 1)
        end)
      end,
      prev_gap = function()
        on_row(buf, function(s, i)
          jump_gap(s, i, -1)
        end)
      end,
      filter = function()
        local s = state[buf]
        if not s then
          return
        end
        s.filter:prompt(function()
          if state[buf] == s then
            rebuild(buf, s)
            notify.info(M.status_text(s))
          end
        end)
      end,
      filter_pop = function()
        local s = state[buf]
        if not (s and (s.filter:is_active() or s.range)) then
          return notify.info("no filter to drop")
        end
        -- The newest goes: the range when no clause came after it.
        if s.range and #s.filter.stack <= (s.range_at or 0) then
          s.range, s.range_at = nil, nil
        else
          s.filter:pop()
        end
        rebuild(buf, s)
      end,
      filter_clear = function()
        local s = state[buf]
        if not (s and (s.filter:is_active() or s.range)) then
          return notify.info("no filter to drop")
        end
        s.filter:clear()
        s.range, s.range_at = nil, nil
        rebuild(buf, s)
      end,
      range = function()
        local s = state[buf]
        if not s then
          return
        end
        vim.ui.input({
          prompt = ("time range (%s; 00:00-01:00, +2h, -30m, m = marks): "):format(s.tz),
          default = s.range and s.range.mode == s.tz and s.range.text or nil,
        }, function(text)
          if not text or text == "" or state[buf] ~= s then
            return
          end
          local ok, err = M.set_range(buf, text)
          if not ok then
            return notify.warn("time range: " .. tostring(err))
          end
          notify.info(M.status_text(s))
        end)
      end,
      tz = function()
        local s = state[buf]
        if not s then
          return
        end
        M.set_tz(buf, clock.next(s.tz))
        notify.info("time: " .. s.tz)
      end,
      mode = function()
        local s = state[buf]
        if not s then
          return
        end
        s.mode = pagesource.next_mode(s.mode)
        rebuild_pagesources(buf, s)
        notify.info("page source: " .. s.mode)
      end,
      mark = function()
        on_row(buf, function(s, i)
          M.toggle_mark(buf, M.entry_index(s, i))
        end)
      end,
      quit = function()
        local win = api.nvim_get_current_win()
        if #api.nvim_tabpage_list_wins(0) > 1 then
          api.nvim_win_close(win, false)
        else
          vim.cmd("enew")
        end
      end,
      help = function()
        local keys, lines = state[buf].keys, {}
        for _, name in ipairs(ORDER) do
          if ACTIONS[name] and (keys[name] or handlers(buf)[name]) then
            lines[#lines + 1] = ("%-10s %s"):format(
              keys[name] and table.concat(keys[name], " ") or "(no key)",
              ACTIONS[name].desc
            )
          end
        end
        notify.info("reading copy keys:\n" .. table.concat(lines, "\n"))
      end,
    }
    for name, a in pairs(host.actions) do
      local run = a.run
      if run then
        out[name] = function()
          run(buf)
        end
      end
    end
    return out
  end

  --- Run an action of the reading copy in the current buffer, by name (the menu's
  --- entries; the same handler the key runs).
  ---@param name string
  function M.run(name)
    local buf = api.nvim_get_current_buf()
    if not state[buf] then
      return
    end
    local fn = handlers(buf)[name]
    if fn then
      fn()
    end
  end

  --- The key of an action in the reading copy of the current buffer, as the menu shows it beside
  --- the entry: the first one bound, nil when the host's `Config.keys` switch the action off.
  ---@param name string
  ---@return string|nil
  function M.key(name)
    local s = state[api.nvim_get_current_buf()]
    local lhs = s and s.keys[name]
    return lhs and lhs[1] or nil
  end

  --- Bind the keys of a reading copy.
  ---@param buf integer
  ---@return table<string, string[]> keys  what got bound, by action
  local function bind(buf)
    local rhs = handlers(buf)
    local actions = {}
    -- An action nothing runs (a host's entry without `run`) gets no key, and the order names only what is there.
    for name, a in pairs(ACTIONS) do
      if rhs[name] then
        actions[name] = { default = a.default, desc = "log view: " .. a.desc, rhs = rhs[name] }
      end
    end
    local order = {}
    for _, name in ipairs(ORDER) do
      if actions[name] then
        order[#order + 1] = name
      end
    end
    local bound = require("lib.nvim.bindings.keymap").register(
      host.name,
      { actions = actions, order = order },
      host.config().keys,
      { buffer = buf, surface = "log_view" }
    )
    local keys = {}
    for _, e in ipairs(bound) do
      if e.bound and e.lhs then
        keys[e.name] = keys[e.name] or {}
        table.insert(keys[e.name], e.lhs)
      end
    end
    return keys
  end

  M.open_original = open_original

  --- The position in the doc of the entry a tree row belongs to.
  ---@param s Lib.Logview.View.State
  ---@param i integer  tree row
  ---@return integer|nil
  function M.entry_index(s, i)
    local row = s.tree:row(entry_row_of(s, i))
    local id = row and row.node.kind == "entry" and row.id
    return id and tonumber(tostring(id):match("^e(%d+)$")) or nil
  end

  --- The entry at a buffer line of a reading copy (a body line: its entry).
  ---@param buf integer
  ---@param lnum integer  1-based buffer line
  ---@return integer|nil index  position in `doc.entries`
  ---@return Lib.Logview.Entry|nil
  function M.entry_at(buf, lnum)
    local s = state[buf]
    if not s or lnum <= HEADER then
      return nil
    end
    local idx = M.entry_index(s, lnum - HEADER)
    return idx, idx and s.doc.entries[idx] or nil
  end

  --- The catalog items that name the entry at a buffer line (a body line: its
  --- entry; a folded run or block: any of its entries), with the catalog.
  ---@param buf integer
  ---@param lnum integer  1-based buffer line
  ---@return Lib.Logview.View.KnownItem[]|nil items  nil when the catalog names none
  function M.known_at(buf, lnum)
    local s = state[buf]
    if not s or lnum <= HEADER or s.known.count == 0 then
      return nil
    end
    local row = s.tree:row(entry_row_of(s, lnum - HEADER))
    if not (row and row.node.kind == "entry" and row.node.data) then
      return nil
    end
    local pos = tonumber(tostring(row.id):match("^e(%d+)$"))
    local ks = pos and known_of(s, pos, row.node.data.entry)
    if not ks then
      return nil
    end
    local out = {}
    for k, idx in ipairs(ks) do
      out[k] = s.catalog[idx]
    end
    return out
  end

  --- Mark or unmark entry `i` of `buf` for the diff; a third mark drops the oldest.
  ---@param buf integer
  ---@param i integer|nil
  function M.toggle_mark(buf, i)
    if not (i and state[buf]) then
      return
    end
    local touched = { [buf] = true }
    for n, m in ipairs(marked) do
      if m.buf == buf and m.i == i then
        table.remove(marked, n)
        draw_marks(buf)
        return
      end
    end
    marked[#marked + 1] = { buf = buf, i = i }
    if #marked > 2 then
      touched[table.remove(marked, 1).buf] = true
    end
    for b in pairs(touched) do
      draw_marks(b)
    end
    if #marked == 2 then
      notify.info(host.marked_hint)
    end
  end

  --- The marked entries, oldest first.
  ---@return { buf: integer, i: integer, entry: Lib.Logview.Entry, doc: Lib.Logview.Doc }[]
  function M.marked()
    local out = {}
    for _, m in ipairs(marked) do
      local s = state[m.buf]
      if s and s.doc.entries[m.i] then
        out[#out + 1] = { buf = m.buf, i = m.i, entry = s.doc.entries[m.i], doc = s.doc }
      end
    end
    return out
  end

  --- Drop every diff mark.
  function M.clear_marks()
    local bufs = {}
    for _, m in ipairs(marked) do
      bufs[m.buf] = true
    end
    marked = {}
    for b in pairs(bufs) do
      draw_marks(b)
    end
  end

  --- Put the cursor on entry `i` of `buf` (in a window showing it, else the current one).
  ---@param buf integer
  ---@param i integer
  ---@return boolean moved
  function M.goto_entry(buf, i)
    local s = state[buf]
    local at = s and M.row_of_entry(s, i)
    if not at then
      return false
    end
    local win = api.nvim_get_current_win()
    if api.nvim_win_get_buf(win) ~= buf then
      win = vim.fn.win_findbuf(buf)[1]
      if win then
        api.nvim_set_current_win(win)
      else
        win = api.nvim_get_current_win()
        api.nvim_win_set_buf(win, buf)
      end
    end
    api.nvim_win_set_cursor(win, { at + HEADER, 0 })
    return true
  end

  --- The context a range text of reading copy `buf` is read in: its time mode,
  --- the first day, the entry under the cursor (of a window showing `buf`) and
  --- the entries marked in it (`m`).
  ---@param buf integer
  ---@return Lib.Logview.RangeCtx|nil
  function M.range_context(buf)
    local s = state[buf]
    if not s then
      return nil
    end
    local cursor
    local win = api.nvim_get_current_win()
    if api.nvim_win_get_buf(win) ~= buf then
      win = vim.fn.bufwinid(buf)
    end
    if win ~= -1 then
      local _, e = M.entry_at(buf, api.nvim_win_get_cursor(win)[1])
      cursor = e
    end
    local marks = {}
    for _, m in ipairs(M.marked()) do
      if m.buf == buf then
        marks[#marks + 1] = m.entry
      end
    end
    local mode = s.tz --[[@as Lib.Logview.RangeMode]]
    return range.context(s.doc.entries, mode, s.base, cursor, marks)
  end

  --- Show only the entries of a time range in reading copy `buf` (replaces a
  --- range set before). `r` is a range text (`core.range.parse`, read in the
  --- current time mode) or a parsed range.
  ---@param buf integer
  ---@param r string|Lib.Logview.Range
  ---@return boolean ok
  ---@return string|nil err
  function M.set_range(buf, r)
    local s = state[buf]
    if not s then
      return false, "not a reading copy"
    end
    if type(r) == "string" then
      local ctx = M.range_context(buf) --[[@as Lib.Logview.RangeCtx]]
      local parsed, err = range.parse(r, ctx)
      if not parsed then
        return false, err
      end
      r = parsed
    end
    if type(r) ~= "table" or not range.valid_mode(r.mode) then
      return false, "not a time range"
    end
    -- A range made on a clock (a timeline column, a click in the live view) in a
    -- log without a date: its label shows clocks, never 1970.
    if r.undated == nil and r.mode ~= "relative" and range.undated(s.doc.entries) then
      r.undated = true
    end
    s.range = r
    s.range_at = #s.filter.stack
    rebuild(buf, s)
    return true
  end

  --- Drop the time range of reading copy `buf`.
  ---@param buf integer
  function M.clear_range(buf)
    local s = state[buf]
    if not (s and s.range) then
      return
    end
    s.range, s.range_at = nil, nil
    rebuild(buf, s)
  end

  --- Switch the time column of reading copy `buf` to `mode` ("original", "utc",
  --- "relative"); the rows stay as they are unfolded.
  ---@param buf integer
  ---@param mode string
  ---@return boolean ok
  function M.set_tz(buf, mode)
    local s = state[buf]
    if not (s and clock.valid(mode)) then
      return false
    end
    s.tz = mode
    M.update_cols(s)
    redraw(buf, s)
    return true
  end

  --- One end of a range as `OpenOpts.from`/`to` read it back: a date and time,
  --- or (relative time, a log without a date) a clock counted from `day0`. nil
  --- for a clock past `range.MAX_HOUR`, which a range text cannot write.
  ---@param ms integer
  ---@param day0 integer|nil  set when only clocks can be written
  ---@return string|nil
  local function point_of(ms, day0)
    if not day0 then
      return time.format(ms, "datetime")
    end
    -- Nothing is before `day0`: the start of the log stands for anything earlier.
    local left = math.max(ms - day0, 0)
    local hours = math.floor(left / 3600000)
    if hours > range.MAX_HOUR then
      return nil
    end
    return ("%02d:%02d:%02d.%03d"):format(
      hours,
      math.floor(left / 60000) % 60,
      math.floor(left / 1000) % 60,
      left % 1000
    )
  end

  ---@class Lib.Logview.View.SessionState
  ---@field path string  the log file (`archive::member` for one inside an archive)
  ---@field tz string  time mode shown
  ---@field from? string  start of the time range, as `OpenOpts.from` reads it
  ---@field to? string  end of the time range (exclusive)
  ---@field range_tz? string  the clock `from`/`to` are on, when it is not `tz`
  ---@field filter? Lib.Logview.View.Clause[]  the filter stack

  --- What opens reading copy `buf` again as it is shown now: pass the fields to
  --- `open` (`OpenOpts`). nil for any other buffer, and for a merged view (no one
  --- file opens it). A range that reaches past what a range text can write (more
  --- than 99 hours of relative time or of a log without dates) keeps its start
  --- only, or nothing.
  ---@param buf integer
  ---@return Lib.Logview.View.SessionState|nil
  function M.session_state(buf)
    local s = state[buf]
    -- Neither a merged view nor a followed stream is one file that opens it again.
    if not s or s.doc.files or followers[buf] then
      return nil
    end
    local out = { path = s.doc.path, tz = s.tz }
    local r = s.range
    if r then
      local day0
      if r.mode == "relative" or range.undated(s.doc.entries) then
        day0 = range.day0(s.doc.entries, r.mode, s.base)
      end
      local from = r.from and point_of(r.from, day0)
      if not r.from or from then
        out.from = from
        out.to = r.to and point_of(r.to, day0)
      end
      if (out.from or out.to) and r.mode ~= s.tz then
        out.range_tz = r.mode
      end
    end
    if #s.filter.stack > 0 then
      out.filter = {}
      for i, c in ipairs(s.filter.stack) do
        out.filter[i] = { field = c.field, mode = c.mode, term = c.term, negate = c.negate }
      end
    end
    return out
  end

  --- The clauses of `OpenOpts.filter`: a text as `gf` takes it without
  --- pickers.nvim (`/…/`, `!`, `json:`), or a stack. A clause that is not one is
  --- left out and reported.
  ---@param value any
  ---@param has_json boolean
  ---@return Lib.Logview.View.Clause[]
  local function clauses_of(value, has_json)
    if type(value) == "string" then
      return { filter.parse_text(value, has_json) }
    end
    local out, bad = {}, 0
    for _, c in ipairs(type(value) == "table" and value or {}) do
      if
        type(c) == "table"
        and type(c.field) == "string"
        and type(c.term) == "string"
        and (c.mode == "substr" or c.mode == "regex")
      then
        out[#out + 1] = { field = c.field, mode = c.mode, term = c.term, negate = c.negate == true }
      else
        bad = bad + 1
      end
    end
    if bad > 0 or type(value) ~= "table" then
      notify.warn("filter: not a filter, left out")
    end
    return out
  end

  --- The columns that depend on the state: the time in the current mode (its width
  --- measured over the doc once per switch) and, in a merged view, the file tag.
  ---@param s Lib.Logview.View.State
  function M.update_cols(s)
    local tz, base = s.tz, s.base
    local function time_of(e)
      return clock.text(e, tz, base)
    end
    local width = 0
    for _, e in ipairs(s.doc.entries) do
      local w = #time_of(e)
      if w > width then
        width = w
      end
    end
    local cols = { time = time_of, time_width = math.max(width, 1), offset = left_out(s.doc) }
    local files = s.doc.files
    if files then
      local tw = 0
      for _, f in ipairs(files) do
        tw = math.max(tw, vim.fn.strdisplaywidth(f.tag))
      end
      cols.tag = function(e)
        local f = e.file and files[e.file]
        return f and f.tag or nil
      end
      cols.tag_width = tw
    end
    s.cols = cols
  end

  ---@class Lib.Logview.View.OpenOpts
  ---@field tz? string  time mode to start in (default `Config.time_mode`)
  ---@field from? string  start of a time range (`core.range`), read in that time mode
  ---@field to? string  end of a time range (exclusive)
  ---@field range_tz? string  time mode `from`/`to` are read in (default the one started in)
  ---@field filter? string|Lib.Logview.View.Clause[]  filter to start with (a text as `gf` takes it, or a stack)
  ---@field quiet? boolean  say nothing about a format nobody knows

  --- Lines of the stream a doc was cut from that are no longer in it (a followed stream past its limit).
  ---@param doc Lib.Logview.Doc
  ---@return integer
  left_out = function(doc)
    local cut = doc.left_out
    return cut and cut.lines or 0
  end

  --- The row that says what a followed stream left out, nil while it holds everything.
  ---@param doc Lib.Logview.Doc
  ---@return string|nil
  left_out_text = function(doc)
    local cut = doc.left_out
    if not cut or cut.lines == 0 then
      return nil
    end
    return ("── … %d earlier line%s left out (%s; the view keeps the last %d lines, %s) ──"):format(
      cut.lines,
      cut.lines == 1 and "" or "s",
      size_text(cut.bytes),
      cut.max_lines,
      size_text(cut.max_bytes)
    )
  end

  --- Put the state of `doc` into buffer `buf` (a new one, or in place of the one before, whose keys stay
  --- bound). No window is touched and nothing is drawn.
  ---@param buf integer
  ---@param doc Lib.Logview.Doc
  ---@param opts Lib.Logview.View.OpenOpts
  ---@return Lib.Logview.View.State s
  ---@return boolean fresh  the buffer had no state before
  local function install(buf, doc, opts)
    ---@type Lib.Logview.View.State
    local s
    local ctx = {
      note = function()
        local zones = require("lib.lua.logview.merge").zone_text(doc)
        return left_out_text(doc) or (zones and ("── %s ──"):format(zones)) or nil
      end,
      mode = function()
        return s.mode
      end,
      on_pagesource = function(id)
        s.ps_ids[id] = true
      end,
      own = function()
        return host.config().own_frames
      end,
    }
    -- A log alone whose clock has no date: on a day, for distances, gaps,
    -- relative time, time ranges and the timeline (`core.merge.place_alone`).
    require("lib.lua.logview.merge").place_alone(doc)
    local folded, runs, blocks = collapse.fold(doc.entries)
    local run_of = {}
    for _, e in ipairs(folded) do
      if e.rep then
        for m = e.rep.first + 1, e.rep.first + e.rep.n - 1 do
          run_of[m] = e.rep.first
        end
      end
    end
    local zoneless, undated = 0, 0
    for _, e in ipairs(doc.entries) do
      if e.t_ms and e.offset_min == nil and e.dated ~= false then
        zoneless = zoneless + 1
      end
      if e.dated == false then
        undated = undated + 1
      end
    end
    local items, problems = host.known.load()
    if #problems > 0 and reported_problems ~= problems then
      reported_problems = problems
      notify.warn(
        ("catalog of known messages: %d problem(s)\n%s"):format(
          #problems,
          table.concat(problems, "\n")
        )
      )
    end
    local show_all = not host.config().collapse
    ---@type string
    local tz = "original"
    if clock.valid(opts.tz) then
      tz = opts.tz --[[@as string]]
    elseif clock.valid(host.config().time_mode) then
      tz = host.config().time_mode
    end
    -- Line numbers are per log: a merged view needs the digits of its longest one.
    local longest = doc.lines
    if doc.files then
      longest = 1
      for _, f in ipairs(doc.files) do
        longest = math.max(longest, f.lines)
      end
    end
    local items_all, items_folded = positioned(doc.entries), positioned(folded)
    local shown = show_all and items_all or items_folded
    s = {
      doc = doc,
      tree = build_tree(shown, ctx),
      shown = shown,
      -- The fields read `s` only when the filter runs; by then it is set.
      filter = filter.new(filter.fields(function(e)
        return level_of(s, e)
      end, function(e)
        local f = doc.files and e.file and doc.files[e.file]
        return f and f.tag or nil
      end)),
      cols = {},
      width = #tostring(math.max(longest + left_out(doc), 1)),
      mode = host.config().pagesource_mode,
      ps_ids = {},
      keys = {},
      show_all = show_all,
      folded = folded,
      items_all = items_all,
      items_folded = items_folded,
      runs = runs,
      blocks = blocks,
      run_of = run_of,
      entries = show_all and doc.entries or folded,
      ctx = ctx,
      tz = tz,
      base = clock.base(doc.entries),
      zoneless = zoneless,
      undated = undated,
      badges = {},
      catalog = items,
      known = host.known.match(doc, items),
    }
    M.update_cols(s)
    local old = state[buf]
    local fresh = old == nil
    -- A refresh replaces the state: the old one's status lines go with it, its keys stay bound.
    if old then
      detach_status(buf, true)
    end
    s.keys = old and old.keys or bind(buf)
    state[buf] = s
    return s, fresh
  end

  --- Open (or refresh) the reading copy of a parsed doc.
  ---@param doc Lib.Logview.Doc
  ---@param opts? Lib.Logview.View.OpenOpts
  ---@return integer bufnr
  ---@return integer winid
  function M.open(doc, opts)
    opts = opts or {}
    render.define_groups(host.hl)
    local buf = M.find(doc.path)
    if not buf then
      buf = api.nvim_create_buf(false, true)
      api.nvim_buf_set_name(buf, host.scheme .. "://" .. doc.path:gsub("\\", "/"))
      for opt, value in pairs({
        buftype = "nofile",
        bufhidden = "hide",
        swapfile = false,
        modifiable = false,
      }) do
        api.nvim_set_option_value(opt, value, { buf = buf })
      end
      api.nvim_set_option_value("filetype", host.filetype, { buf = buf })
    end
    local win = vim.fn.bufwinid(buf)
    if win == -1 then
      vim.cmd(SPLIT[host.config().split] or SPLIT.right)
      win = api.nvim_get_current_win()
      api.nvim_win_set_buf(win, buf)
    else
      api.nvim_set_current_win(win)
    end

    local s, fresh = install(buf, doc, opts)

    -- `signcolumn`: the catalog's `⚑` (`draw_known`) shows even where the config turns signs off;
    -- `auto` takes no column while no row has one.
    for opt, value in pairs({
      wrap = false,
      cursorline = true,
      list = false,
      foldenable = false,
      signcolumn = "auto",
    }) do
      api.nvim_set_option_value(opt, value, { win = win, scope = "local" })
    end
    attach_status(buf, win)
    redraw(buf, s)
    api.nvim_win_set_cursor(win, { math.min(HEADER + 1, api.nvim_buf_line_count(buf)), 0 })

    if fresh then
      if host.on_first_open then
        host.on_first_open(buf)
      end
      -- Buffer-local and without a group: they go with the buffer, nothing stays behind.
      api.nvim_create_autocmd("BufWinEnter", {
        buffer = buf,
        callback = function()
          detach_status(buf)
          attach_status(buf, api.nvim_get_current_win())
        end,
      })
      api.nvim_create_autocmd("BufWinLeave", {
        buffer = buf,
        callback = function()
          -- The window still shows the buffer while this runs: drop the line on the
          -- next tick, once the window holds whatever replaced it.
          vim.schedule(function()
            detach_status(buf)
          end)
        end,
      })
      api.nvim_create_autocmd("BufWipeout", {
        buffer = buf,
        callback = function()
          detach_status(buf, true)
          state[buf] = nil
          local follower = followers[buf]
          if follower then
            follower.close()
          end
          if host.on_close then
            pcall(host.on_close, buf)
          end
          for n = #marked, 1, -1 do
            if marked[n].buf == buf then
              table.remove(marked, n)
            end
          end
        end,
      })
    end
    if not doc.known and not opts.quiet then
      notify.info("log view: format unknown, shown line by line")
    end
    if opts.filter then
      s.filter.stack = clauses_of(opts.filter, s.filter.fields.json ~= nil)
    end
    local ranged = false
    if opts.from or opts.to then
      local shown_tz = s.tz
      if clock.valid(opts.range_tz) then
        s.tz = opts.range_tz --[[@as string]]
      end
      local ok, err = M.set_range(buf, (opts.from or "") .. " .. " .. (opts.to or ""))
      s.tz = shown_tz
      ranged = ok
      if not ok then
        notify.warn("time range (--from/--to): " .. tostring(err))
      end
    end
    -- `set_range` rebuilt already (through the filter); the status line reads `tz`.
    if ranged and s.range.mode ~= s.tz then
      redraw(buf, s)
    elseif not ranged and s.filter:is_active() then
      rebuild(buf, s)
    end
    return buf, win
  end

  ---@class Lib.Logview.View.FollowOpts : Lib.Logview.View.OpenOpts
  ---@field name string  what is followed; the buffer is `<scheme>://<name>`
  ---@field max_lines? integer  lines kept, the oldest fall out (default 5000)
  ---@field max_bytes? integer  bytes kept (default 2 MiB)
  ---@field batch_ms? integer  the least time between two redraws (default 100)
  ---@field build? fun(text: string, name: string): Lib.Logview.Doc  default `lib.lua.logview.doc.build`
  ---@field on_close? fun(buf: integer)  the buffer is going, or another stream took it over: stop what feeds it

  ---@class Lib.Logview.View.Follower
  ---@field buf integer
  ---@field win integer
  ---@field append fun(text: string)  the next block of the stream, cut anywhere
  ---@field flush fun()  show what came in now
  ---@field finish fun()  the stream is over: its last line counts though no line feed ends it
  ---@field stop fun()  take no more text; the reading copy stays as it is
  ---@field stats fun(): { lines: integer, bytes: integer, left_out_lines: integer, left_out_bytes: integer }

  --- Open a reading copy that follows a stream: the caller hands in the blocks as they come
  --- (`append`), the view shows them in batches.
  ---
  --- What is kept has a limit in lines and in bytes; past it the oldest lines fall out and a row at
  --- the top says how many. Control sequences never reach the buffer (`lib.lua.logview.ansi`). A
  --- window whose cursor is on the last row follows the stream; any other stays on its entry.
  ---
  --- Whatever writes the stream (a process, a socket) is the caller's: the view starts and stops
  --- nothing, it calls `on_close` when the buffer goes.
  ---@param opts Lib.Logview.View.FollowOpts
  ---@return Lib.Logview.View.Follower
  function M.follow(opts)
    local name = opts.name
    local max_lines = math.max(1, opts.max_lines or 5000)
    local max_bytes = math.max(1, opts.max_bytes or 2 * 1024 * 1024)
    local batch_ms = math.max(0, opts.batch_ms or 100)
    local build = opts.build or require("lib.lua.logview.doc").build
    -- A carriage return ends a line here: a progress display is one line a step, not one glued line.
    local ansi = require("lib.lua.logview.ansi").stream({ cr_ends_line = true })
    local uv = vim.uv or vim.loop

    -- The kept lines are `lines[first..last]`; `first` moves on as the oldest fall out.
    local lines, first, last, bytes = {}, 1, 0, 0
    local cut_lines, cut_bytes = 0, 0
    -- The line that has no end yet, in the pieces it came in (joined once, when it ends).
    local parts, parts_n, parts_bytes = {}, 0, 0
    local dirty, stopped, closed = false, false, false
    local timer ---@type uv.uv_timer_t|nil
    local waiting = false
    local took_ms = 0
    local buf

    ---@param line string
    local function push(line)
      last = last + 1
      lines[last] = line
      bytes = bytes + #line + 1
      while last > first and (last - first + 1 > max_lines or bytes > max_bytes) do
        local gone = lines[first]
        lines[first] = nil
        first = first + 1
        bytes = bytes - #gone - 1
        cut_lines = cut_lines + 1
        cut_bytes = cut_bytes + #gone + 1
      end
      -- The freed slots of a long run: start the list again at 1.
      if first > 4 * max_lines then
        local moved = {}
        for k = first, last do
          moved[#moved + 1] = lines[k]
        end
        lines, first, last = moved, 1, #moved
      end
      dirty = true
    end

    ---@return Lib.Logview.Doc
    local function doc_now()
      local doc = build(table.concat(lines, "\n", first, last), name)
      doc.path = name
      doc.left_out = cut_lines > 0
          and { lines = cut_lines, bytes = cut_bytes, max_lines = max_lines, max_bytes = max_bytes }
        or nil
      return doc
    end

    --- The entries of a doc by the line of the stream they start at.
    ---@param doc Lib.Logview.Doc
    ---@return table<integer, integer>
    local function by_line(doc)
      local out, off = {}, left_out(doc)
      for i, e in ipairs(doc.entries) do
        out[e.src + off] = i
      end
      return out
    end

    local function show()
      if closed or not dirty or not api.nvim_buf_is_valid(buf) then
        return
      end
      local started = uv.hrtime()
      dirty = false
      local old = state[buf]
      if not old then
        return
      end
      local off = left_out(old.doc)
      -- What the reader did with the view: unfolded entries, and per window where the cursor is.
      local unfolded = {}
      for i = 1, old.tree:count() do
        local row = old.tree:row(i)
        if row and row.node.kind == "entry" and row.expanded then
          unfolded[row.node.data.entry.src + off] = true
        end
      end
      local end_line = api.nvim_buf_line_count(buf)
      local wins = {}
      for _, w in ipairs(vim.fn.win_findbuf(buf)) do
        local c = api.nvim_win_get_cursor(w)
        local keep = { line = c[1], col = c[2], at_end = c[1] >= end_line }
        if not keep.at_end and c[1] > HEADER then
          local at = entry_row_of(old, c[1] - HEADER)
          local row = old.tree:row(at)
          if row and row.node.kind == "entry" then
            keep.src = row.node.data.entry.src + off
            keep.below = c[1] - HEADER - at
          end
          keep.topline = api.nvim_win_call(w, function()
            return vim.fn.line("w0")
          end)
        end
        wins[w] = keep
      end
      local marks = {}
      for _, m in ipairs(marked) do
        local e = m.buf == buf and old.doc.entries[m.i]
        if e then
          marks[m] = e.src + off
        end
      end

      local doc = doc_now()
      local s = install(buf, doc, { tz = old.tz })
      s.filter.stack = old.filter.stack
      s.range, s.range_at = old.range, old.range_at
      s.show_all, s.mode, s.timeline = old.show_all, old.mode, old.timeline
      local index = by_line(doc)
      for n = #marked, 1, -1 do
        local m = marked[n]
        if m.buf == buf then
          local i = marks[m] and index[marks[m]]
          if i then
            m.i = i
          else
            table.remove(marked, n)
          end
        end
      end
      for _, w in ipairs(vim.fn.win_findbuf(buf)) do
        attach_status(buf, w)
      end
      rebuild(buf, s)
      for src in pairs(unfolded) do
        local i = index[src]
        local at = i and s.tree:row_of("e" .. i)
        local row = at and s.tree:row(at)
        if row and row.expandable and not row.expanded then
          apply_all(buf, s, s.tree:expand(row.id))
        end
      end
      local now_end = api.nvim_buf_line_count(buf)
      for w, keep in pairs(wins) do
        if api.nvim_win_is_valid(w) and api.nvim_win_get_buf(w) == buf then
          if keep.at_end then
            api.nvim_win_set_cursor(w, { now_end, keep.col })
          else
            local i = keep.src and index[keep.src]
            local at = i and M.row_of_entry(s, i)
            local line = at and math.min(at + HEADER + keep.below, now_end)
              or math.min(keep.line, now_end)
            local top = keep.topline and math.max(1, keep.topline + line - keep.line)
            api.nvim_win_call(w, function()
              if top then
                vim.fn.winrestview({ topline = top, lnum = line, col = keep.col })
              else
                api.nvim_win_set_cursor(w, { line, keep.col })
              end
            end)
          end
        end
      end
      took_ms = (uv.hrtime() - started) / 1e6
    end

    local function schedule()
      if waiting or stopped or closed or not timer then
        return
      end
      waiting = true
      -- A view that takes long to draw draws less often: four parts of five stay for the editor.
      local wait = math.min(math.max(batch_ms, math.floor(took_ms * 4)), 2000)
      timer:start(
        wait,
        0,
        vim.schedule_wrap(function()
          waiting = false
          show()
        end)
      )
    end

    local doc = build("", name)
    doc.path = name
    local win
    buf, win = M.open(doc, vim.tbl_extend("force", {}, opts, { quiet = true }))
    timer = uv.new_timer()

    local handle = { buf = buf, win = win }
    local NEWLINE = string.char(10)

    --- The pieces of the open line as one text; none are left.
    ---@return string
    local function take_parts()
      if parts_n == 0 then
        return ""
      end
      local line = parts_n == 1 and parts[1] or table.concat(parts, "", 1, parts_n)
      parts, parts_n, parts_bytes = {}, 0, 0
      return line
    end

    --- How many bytes at the end of `s` are the start of a UTF-8 character whose rest is not there yet.
    ---@param s string
    ---@return integer
    local function open_char(s)
      local len = #s
      for back = 1, math.min(3, len) do
        local b = s:byte(len - back + 1)
        if b >= 192 then
          local want = b >= 240 and 4 or b >= 224 and 3 or 2
          return back < want and back or 0
        elseif b < 128 then
          return 0
        end
      end
      return 0
    end

    function handle.append(text)
      if stopped or closed or type(text) ~= "string" or text == "" then
        return
      end
      local data = ansi:feed(text)
      local from = 1
      local nl = data:find(NEWLINE, 1, true)
      if nl then
        push(take_parts() .. data:sub(1, nl - 1))
        from = nl + 1
        while true do
          nl = data:find(NEWLINE, from, true)
          if not nl then
            break
          end
          push(data:sub(from, nl - 1))
          from = nl + 1
        end
      end
      if from <= #data then
        parts_n = parts_n + 1
        parts[parts_n] = from == 1 and data or data:sub(from)
        parts_bytes = parts_bytes + #data - from + 1
      end
      -- A line without an end is not kept without a limit either. It is cut between two characters: the
      -- start of one the block ended in waits for its rest.
      if parts_bytes > max_bytes then
        local line = take_parts()
        local keep = #line - open_char(line)
        if keep > 0 then
          push(line:sub(1, keep))
          line = line:sub(keep + 1)
        end
        if line ~= "" then
          parts_n, parts_bytes = 1, #line
          parts[1] = line
        end
      end
      if dirty then
        schedule()
      end
    end

    function handle.flush()
      if timer and waiting then
        timer:stop()
        waiting = false
      end
      show()
    end

    function handle.finish()
      if stopped or closed then
        return
      end
      ansi:reset()
      if parts_n > 0 then
        push(take_parts())
      end
      handle.flush()
      handle.stop()
    end

    function handle.stop()
      if not stopped and not closed then
        -- What came in before is shown, not dropped with the batch it waited for.
        show()
      end
      stopped = true
      if timer then
        timer:stop()
        if not timer:is_closing() then
          timer:close()
        end
        timer = nil
      end
    end

    function handle.stats()
      return {
        lines = last - first + 1,
        bytes = bytes,
        left_out_lines = cut_lines,
        left_out_bytes = cut_bytes,
      }
    end

    --- The buffer is going (`BufWipeout`).
    function handle.close()
      if closed then
        return
      end
      closed = true
      handle.stop()
      if followers[buf] == handle then
        followers[buf] = nil
      end
      if opts.on_close then
        pcall(opts.on_close, buf)
      end
    end

    -- A reading copy of the same name followed before: that stream is over for the view, and who feeds
    -- it hears so.
    local before = followers[buf]
    if before then
      before.close()
    end
    followers[buf] = handle
    return handle
  end

  --- Close every reading copy (UI-52): windows first, then the buffers (UI-55).
  function M.close_all()
    for buf in pairs(state) do
      if api.nvim_buf_is_valid(buf) then
        for _, w in ipairs(vim.fn.win_findbuf(buf)) do
          if #api.nvim_list_wins() > 1 then
            pcall(api.nvim_win_close, w, true)
          end
        end
        pcall(api.nvim_buf_delete, buf, { force = true })
      end
      state[buf] = nil
    end
  end

  return M
end

return F
