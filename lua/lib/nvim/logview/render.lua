---@module 'lib.nvim.logview.render'
--- One tree row -> one buffer line plus its highlight spans.
---
---   `  64 ▸ 07:59:21.516  REQ    GET /source → page source · 214 nodes (177 ms)`
---   `       ▾   Button "Scan" #scan clickable [800,400][1300,520]`
---
--- The original line number leads every entry row, so a row is quotable as
--- `file:line`; body rows are indented under the entry's text.

local M = {}

M.KIND_WIDTH = 5
M.TIME_WIDTH = 12

local MARK_OPEN, MARK_CLOSED, MARK_LEAF = "▾", "▸", " "

local LEVEL_HL = {
  error = "LogviewError",
  fatal = "LogviewError",
  warn = "LogviewWarn",
}

--- Highlight groups and their defaults; a colorscheme or the user wins (`default = true`).
M.GROUPS = {
  LogviewHeader = "Title",
  LogviewLnum = "LineNr",
  LogviewMarker = "Special",
  LogviewTime = "Comment",
  LogviewKind = "Keyword",
  LogviewError = "DiagnosticError",
  LogviewWarn = "DiagnosticWarn",
  LogviewNote = "DiagnosticWarn",
  LogviewInfo = "Comment",
  LogviewClass = "Type",
  LogviewText = "String",
  LogviewId = "Identifier",
  LogviewFlag = "Constant",
  LogviewAttr = "Comment",
  LogviewBounds = "Comment",
  LogviewKey = "Identifier",
  LogviewValue = "String",
  LogviewMark = "Search",
  LogviewKnown = "DiagnosticHint",
  LogviewSource = "Comment",
  LogviewRepeat = "Special",
  LogviewException = "DiagnosticError",
  LogviewOwn = "Function",
  LogviewGap = "WarningMsg",
  LogviewDelta = "Comment",
  LogviewFile = "Directory",
}

--- Widest source shown on a row: a class with its method can run to 120
--- characters; the last two dotted parts name it well enough.
M.SOURCE_WIDTH = 40

--- `Vendor.Product.Services.KeepAlive.Call` -> `KeepAlive.Call`, cut to `SOURCE_WIDTH`.
---@param source string
---@return string
function M.short_source(source)
  local last2 = source:match("([^%.]+%.[^%.]+)$") or source
  if vim.fn.strchars(last2) > M.SOURCE_WIDTH then
    last2 = vim.fn.strcharpart(last2, 0, M.SOURCE_WIDTH - 1) .. "…"
  end
  return last2
end

--- Define the groups once (linked defaults; re-running is harmless).
---@param prefix? string  another prefix than `Logview` for the group names (a plugin that had its own before)
function M.define_groups(prefix)
  for group, link in pairs(M.GROUPS) do
    local name = (prefix and prefix ~= "Logview") and (prefix .. group:sub(#"Logview" + 1)) or group
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
end

---@alias Lib.Logview.View.Span { [1]: integer, [2]: integer, [3]: string }

--- How the view fills the columns that depend on its state (all optional: without,
--- the time as written and no file column).
---@class Lib.Logview.View.Cols
---@field time? fun(e: Lib.Logview.Entry): string  the time column (`tz`)
---@field time_width? integer  display width of the time column (default `TIME_WIDTH`)
---@field tag? fun(e: Lib.Logview.Entry): string|nil  the file an entry is from (merged view)
---@field tag_width? integer
---@field offset? integer  lines left out before the doc's first (a followed stream): added to every line number

---@param row Lib.Tree.Row
---@param width integer  digits of the largest original line number
---@param cols? Lib.Logview.View.Cols
---@return string text
---@return Lib.Logview.View.Span[] spans
function M.row(row, width, cols)
  local text, spans = M.row_raw(row, width, cols)
  -- A buffer line cannot hold a line break; a message with one (a stop reason, an
  -- unparsed request) would make nvim_buf_set_lines raise. One byte for one byte,
  -- so the spans stay where they are.
  if text:find("[\r\n]") then
    text = text:gsub("[\r\n]", " ")
  end
  return text, spans
end

--- Pad `s` with spaces to `w` display cells.
---@param s string
---@param w integer
---@return string
local function pad(s, w)
  return s .. string.rep(" ", math.max(0, w - vim.fn.strdisplaywidth(s)))
end

--- `row` before the line breaks are taken out.
---@param row Lib.Tree.Row
---@param width integer
---@param cols? Lib.Logview.View.Cols
---@return string text
---@return Lib.Logview.View.Span[] spans
function M.row_raw(row, width, cols)
  cols = cols or {}
  local node = row.node --[[@as Lib.Logview.View.Node]]
  local mark = row.expandable and (row.expanded and MARK_OPEN or MARK_CLOSED) or MARK_LEAF
  local spans = {}

  if node.kind == "entry" or node.kind == "member" then
    local e = node.data.entry ---@type Lib.Logview.Entry
    local lnum = ("%" .. width .. "d"):format(e.src + (cols.offset or 0))
    local time = pad(cols.time and cols.time(e) or e.time or "", cols.time_width or M.TIME_WIDTH)
    local kind = e.kind .. string.rep(" ", math.max(0, M.KIND_WIDTH - #e.kind))
    local head = ("%s %s %s  %s  "):format(lnum, mark, time, kind)
    spans[#spans + 1] = { 0, #lnum, "LogviewLnum" }
    spans[#spans + 1] = { #lnum + 1, #lnum + 1 + #mark, "LogviewMarker" }
    local t0 = #lnum + 1 + #mark + 1
    spans[#spans + 1] = { t0, t0 + #time, "LogviewTime" }
    local k0 = t0 + #time + 2
    local level_hl = e.level and LEVEL_HL[e.level]
    spans[#spans + 1] = { k0, k0 + #kind, level_hl or "LogviewKind" }
    local tag = cols.tag and cols.tag(e)
    if tag then
      local cell = pad(tag, cols.tag_width or 0) .. "  "
      spans[#spans + 1] = { #head, #head + #tag, "LogviewFile" }
      head = head .. cell
    end
    if e.rep then
      local rep = require("lib.lua.logview.collapse").label(e.rep) .. "  "
      spans[#spans + 1] = { #head, #head + #rep, "LogviewRepeat" }
      head = head .. rep
    end
    if e.source and e.source ~= "" then
      local src = M.short_source(e.source) .. "  "
      spans[#spans + 1] = { #head, #head + #src, "LogviewSource" }
      head = head .. src
    end
    local text = head .. e.text
    if level_hl then
      spans[#spans + 1] = { #head, #text, level_hl }
    end
    if e.note then
      local note = "  ⚠ " .. e.note
      spans[#spans + 1] = { #text, #text + #note, "LogviewNote" }
      text = text .. note
    end
    return text, spans
  end

  -- Body rows: under the entry's text column, two spaces per level below the entry.
  local indent = string.rep(" ", width + 1) .. string.rep("  ", math.max(0, row.depth - 1))
  local head = indent .. mark .. " "
  spans[#spans + 1] = { #indent, #indent + #mark, "LogviewMarker" }
  if node.hl then
    spans[#spans + 1] = { #head, #head + #node.label, node.hl }
  end
  for _, s in ipairs(node.spans or {}) do
    spans[#spans + 1] = { #head + s[1], #head + s[2], s[3] }
  end
  return head .. node.label, spans
end

return M
