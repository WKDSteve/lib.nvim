---@module 'lib.lua.logview.pagesource'
--- Condense an Android page source dump (`getPageSource`, UIAutomator2) into one
--- short row per element:
---
---   Button "Scan" #scan clickable [800,400][1300,520]
---
--- Kept: the class (without `android.widget.` / `android.view.`), `text`,
--- `resource-id` (without the app's `<package>:id/` prefix), `content-desc`,
--- `bounds`, every flag that differs from its default, and every other attribute
--- (`hint`, `rotation`, a package other than the app's). Dropped: `index`, the
--- app's package, and the flags at their default (`checkable="false"` …,
--- `enabled="true"`, `displayed="true"`). Nothing that carries information is lost.
---
--- Modes: `all` (every element), `labelled` (only elements with text, id or
--- description; an element without one is skipped and its children move up a
--- level), `clickable` (only clickable / long-clickable elements, same lifting).
---
--- Pure: no `vim.api`; the XML parser is `lib.lua.xml`.

local M = {}

M.MODES = { "labelled", "all", "clickable" }

--- Flags and their default value: a flag is shown only when it differs.
local FLAG_DEFAULTS = {
  { "checkable", "false" },
  { "checked", "false" },
  { "clickable", "false" },
  { "enabled", "true" },
  { "focusable", "false" },
  { "focused", "false" },
  { "long-clickable", "false" },
  { "password", "false" },
  { "scrollable", "false" },
  { "selected", "false" },
  { "displayed", "true" },
  { "visible-to-user", "true" },
}

--- Attributes with a place of their own in the row (or dropped on purpose).
local HANDLED = {
  class = true,
  text = true,
  ["resource-id"] = true,
  ["content-desc"] = true,
  bounds = true,
  index = true,
}
for _, f in ipairs(FLAG_DEFAULTS) do
  HANDLED[f[1]] = true
end

---@class Lib.Logview.PsRow
---@field depth integer  shown nesting (0 = top)
---@field label string
---@field spans { [1]: integer, [2]: integer, [3]: string }[]  byte ranges (0-based, end exclusive) and group
---@field labelled boolean

---@class Lib.Logview.PsStats
---@field nodes integer  elements in the dump
---@field labelled integer  elements with text, id or description
---@field shown integer  rows of the chosen mode

---@param el table  `{ tag, attrs, children }`
---@return boolean
local function is_labelled(el)
  local a = el.attrs
  return (a.text or "") ~= "" or (a["resource-id"] or "") ~= "" or (a["content-desc"] or "") ~= ""
end

---@param el table
---@return boolean
local function is_clickable(el)
  return el.attrs.clickable == "true" or el.attrs["long-clickable"] == "true"
end

--- The package most elements carry: the app's own, left out of every row.
---@param root table
---@return string|nil
local function dominant_package(root)
  local count, best, best_n = {}, nil, 0
  local function walk(el)
    local p = el.attrs and el.attrs.package
    if p then
      count[p] = (count[p] or 0) + 1
      if count[p] > best_n then
        best, best_n = p, count[p]
      end
    end
    for _, c in ipairs(el.children or {}) do
      if type(c) == "table" then
        walk(c)
      end
    end
  end
  walk(root)
  return best
end

--- Trim whitespace in linear time: `%s+$` would retry from every byte of a long
--- whitespace run (SEC-32), and text nodes come from customer files.
---@param s string
---@return string
local function trim(s)
  local from = s:find("%S")
  if not from then
    return ""
  end
  local to = #s
  while s:find("^%s", to) do
    to = to - 1
  end
  return s:sub(from, to)
end

---@param class string
---@return string
local function short_class(class)
  return (class:gsub("^android%.widget%.", ""):gsub("^android%.view%.", ""))
end

--- Build the row of one element.
---@param el table
---@param pkg string|nil  the app's package
---@return string label
---@return table spans
local function row_of(el, pkg)
  local a = el.attrs
  local parts, spans = {}, {}
  local len = 0
  local function add(s, group)
    if #parts > 0 then
      len = len + 1
    end
    parts[#parts + 1] = s
    if group then
      spans[#spans + 1] = { len, len + #s, group }
    end
    len = len + #s
  end

  add(short_class(a.class or el.tag), "CaselogClass")
  if (a.text or "") ~= "" then
    add('"' .. a.text:gsub("[\r\n]+", " ") .. '"', "CaselogText")
  end
  local id = a["resource-id"] or ""
  if id ~= "" then
    if pkg and id:sub(1, #pkg + 4) == pkg .. ":id/" then
      id = id:sub(#pkg + 5)
    end
    add("#" .. id, "CaselogId")
  end
  if (a["content-desc"] or "") ~= "" then
    add('~"' .. a["content-desc"]:gsub("[\r\n]+", " ") .. '"', "CaselogText")
  end
  for _, f in ipairs(FLAG_DEFAULTS) do
    local v = a[f[1]]
    if v ~= nil and v ~= f[2] then
      add(
        v == "true" and f[1] or v == "false" and ("!" .. f[1]) or (f[1] .. "=" .. v),
        "CaselogFlag"
      )
    end
  end
  local others = {}
  for k, v in pairs(a) do
    if not HANDLED[k] and v ~= "" and not (k == "package" and v == pkg) then
      others[#others + 1] = k
    end
  end
  table.sort(others)
  for _, k in ipairs(others) do
    add(k .. "=" .. a[k], "CaselogAttr")
  end
  if (a.bounds or "") ~= "" then
    add(a.bounds, "CaselogBounds")
  end
  return table.concat(parts, " "), spans
end

--- Parse a page source XML text.
---@param xml string
---@return table|nil root
---@return string|nil err
function M.parse(xml)
  local ok, root, err = pcall(require("lib.lua.xml").decode, xml)
  if not ok then
    return nil, tostring(root)
  end
  if not root then
    return nil, err or "not XML"
  end
  return root
end

--- Condense a parsed dump into rows.
---@param root table
---@param mode? "labelled"|"all"|"clickable"  default `labelled`
---@return Lib.Logview.PsRow[] rows
---@return Lib.Logview.PsStats stats
function M.condense(root, mode)
  mode = mode or "labelled"
  local pkg = dominant_package(root)
  local rows = {}
  local stats = { nodes = 0, labelled = 0, shown = 0 }

  local function keep(el)
    if mode == "all" then
      return true
    end
    if mode == "clickable" then
      return is_clickable(el)
    end
    return is_labelled(el)
  end

  local function walk(el, depth)
    stats.nodes = stats.nodes + 1
    local labelled = is_labelled(el)
    if labelled then
      stats.labelled = stats.labelled + 1
    end
    local shown = keep(el)
    if shown then
      local label, spans = row_of(el, pkg)
      rows[#rows + 1] = { depth = depth, label = label, spans = spans, labelled = labelled }
    end
    local child_depth = shown and depth + 1 or depth
    for _, c in ipairs(el.children or {}) do
      if type(c) == "table" then
        walk(c, child_depth)
      elseif type(c) == "string" and c:find("%S") then
        -- Text content of an element (rare in UIAutomator2 dumps, common in others).
        local text = trim(c):gsub("[\r\n]+", " ")
        rows[#rows + 1] = {
          depth = child_depth,
          label = '"' .. text .. '"',
          spans = { { 0, #text + 2, "CaselogText" } },
          labelled = true,
        }
      end
    end
  end
  walk(root, 0)
  stats.shown = #rows
  return rows, stats
end

--- The mode after `mode` in `MODES` (the view's toggle).
---@param mode string
---@return string
function M.next_mode(mode)
  for i, m in ipairs(M.MODES) do
    if m == mode then
      return M.MODES[i % #M.MODES + 1]
    end
  end
  return M.MODES[1]
end

return M
