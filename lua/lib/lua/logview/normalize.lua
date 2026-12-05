---@module 'lib.lua.logview.normalize'
--- A diff-friendly text form of log entries: what changes from run to run
--- without meaning anything (ids, times, counters) is masked, one line per
--- node, so a diff of two page sources or two runs shows what really differs.
---
---   Button "Scan" #scan clickable [800,400][1300,520]     (bounds kept)
---   Button "Scan" #scan clickable <bounds>                (bounds = true)
---   REQ    POST /element/<n>/click                        (an entry head)
---
--- Masks, in this order (an earlier mask is not touched by a later one):
---   `bounds`  `[x,y][x,y]` -> `<bounds>` (only with `opts.bounds`; else the
---             bounds are kept verbatim, digits included)
---   `ids`     UUIDs and hex runs of 8+ characters with a digit -> `<id>`
---   `times`   `2026-10-29` -> `<date>`, `7:59:21.516` / `07:59:21,5` -> `<time>`
---   `numbers` a digit run standing alone (`42`, `/42/`, `btn_42`) -> `<n>`
---
--- Pure: no `vim.api`; linear patterns only (SEC-32: customer text).

local json = require("lib.lua.logview.json")
local pagesource = require("lib.lua.logview.pagesource")

local M = {}

--- Append the items of `src` to `dst`.
---@param dst string[]
---@param src string[]
local function extend(dst, src)
  for _, v in ipairs(src) do
    dst[#dst + 1] = v
  end
end

---@class Lib.Logview.NormalizeOpts
---@field ids? boolean  mask ids (default true)
---@field times? boolean  mask dates and times (default true)
---@field numbers? boolean  mask standalone numbers (default true)
---@field bounds? boolean  mask page source bounds (default false)

--- Placeholder bytes that cannot occur in UTF-8 text a log produced. The index
--- between them is spelled in letters no mask touches (no digits, no hex).
local KEEP_OPEN, KEEP_CLOSE = "\1Z", "Z\2"
local DIGITS = "ghijklmnopqrstuvwxyz"

---@param n integer
---@return string
local function spell(n)
  local out = ""
  repeat
    local d = n % #DIGITS
    out = DIGITS:sub(d + 1, d + 1) .. out
    n = (n - d) / #DIGITS
  until n == 0
  return out
end

---@param s string
---@return integer
local function unspell(s)
  local n = 0
  for i = 1, #s do
    n = n * #DIGITS + (DIGITS:find(s:sub(i, i), 1, true) - 1)
  end
  return n
end

---@param opts Lib.Logview.NormalizeOpts|nil
---@return Lib.Logview.NormalizeOpts
local function resolve(opts)
  opts = opts or {}
  return {
    ids = opts.ids ~= false,
    times = opts.times ~= false,
    numbers = opts.numbers ~= false,
    bounds = opts.bounds == true,
  }
end

---@param run string
---@return string
local function id_or_keep(run)
  if run:find("%d") and #run >= 8 then
    return "<id>"
  end
  return run
end

--- Mask one line of text.
---@param s string
---@param opts? Lib.Logview.NormalizeOpts
---@return string
function M.text(s, opts)
  local o = resolve(opts)
  local kept = {}
  -- Bounds first: masked, or set aside so the number mask cannot eat their digits.
  s = s:gsub("%[%-?%d+,%-?%d+%]%[%-?%d+,%-?%d+%]", function(b)
    if o.bounds then
      return "<bounds>"
    end
    kept[#kept + 1] = b
    return KEEP_OPEN .. spell(#kept) .. KEEP_CLOSE
  end)
  if o.ids then
    s = s:gsub("%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x", "<id>")
    s = s:gsub("%f[%w]%x%x%x%x%x%x%x%x+%f[%W]", id_or_keep)
  end
  if o.times then
    s = s:gsub("%f[%d]%d%d%d%d%-%d%d?%-%d%d?%f[%D]", "<date>")
    s = s:gsub("%f[%d]%d%d?:%d%d?:%d%d?[%.,:]%d+", "<time>")
    s = s:gsub("%f[%d]%d%d?:%d%d?:%d%d?%f[%D]", "<time>")
  end
  if o.numbers then
    s = s:gsub("%f[%w]%d+%f[^%w]", "<n>")
  end
  if #kept > 0 then
    s = s:gsub(KEEP_OPEN .. "([g-z]+)" .. KEEP_CLOSE, function(n)
      return kept[unspell(n)]
    end)
  end
  return s
end

---@param t table
---@return boolean
local function is_list(t)
  local n = 0
  for _ in pairs(t) do
    n = n + 1
  end
  return n == #t
end

---@param value any
---@return boolean
local function is_page_source(value)
  return type(value) == "string"
    and (value:find("^%s*<%?xml") ~= nil or value:find("^%s*<hierarchy") ~= nil)
end

--- A page source as one row per element (mode `all`: a diff must not hide an
--- element because it lost its label), indented by depth.
---@param xml string
---@param opts? Lib.Logview.NormalizeOpts
---@param indent? string
---@return string[]
function M.pagesource_lines(xml, opts, indent)
  indent = indent or ""
  local root, err = pagesource.parse(xml)
  if not root then
    return { indent .. "invalid XML: " .. tostring(err) }
  end
  local rows = pagesource.condense(root, "all")
  local out = {}
  for i, r in ipairs(rows) do
    out[i] = indent .. string.rep("  ", r.depth) .. M.text(r.label, opts)
  end
  return out
end

--- A JSON value as `path: value` lines, object keys sorted; a page source in a
--- string unfolds to its element rows, a multi-line string to its lines.
---@param value any
---@param opts? Lib.Logview.NormalizeOpts
---@param indent? string
---@return string[]
function M.json_lines(value, opts, indent)
  indent = indent or ""
  local out = {}
  local function walk(v, path)
    if type(v) == "table" and next(v) ~= nil then
      if is_list(v) then
        for i, item in ipairs(v) do
          walk(item, ("%s[%d]"):format(path, i))
        end
      else
        local keys = {}
        for k in pairs(v) do
          keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b)
          return tostring(a) < tostring(b)
        end)
        for _, k in ipairs(keys) do
          walk(v[k], path == "" and tostring(k) or (path .. "." .. tostring(k)))
        end
      end
      return
    end
    local key = path == "" and "value" or path
    if is_page_source(v) then
      out[#out + 1] = indent .. key .. ": page source"
      extend(out, M.pagesource_lines(v, opts, indent .. "  "))
    elseif type(v) == "string" and v:find("\n", 1, true) then
      out[#out + 1] = indent .. key .. ":"
      for l in (v:gsub("\r", "") .. "\n"):gmatch("([^\n]*)\n") do
        out[#out + 1] = indent .. "  " .. M.text(l, opts)
      end
    elseif type(v) == "table" then
      out[#out + 1] = indent .. key .. ": {}"
    elseif type(v) == "string" then
      out[#out + 1] = indent .. key .. ": " .. M.text('"' .. v .. '"', opts)
    elseif v == nil or json.is_null(v) then
      out[#out + 1] = indent .. key .. ": null"
    else
      out[#out + 1] = indent .. key .. ": " .. M.text(tostring(v), opts)
    end
  end
  walk(value, "")
  return out
end

--- A `tree` part's items (`{ label, children? }`) as one row each, indented by
--- depth (the support information's folders and files).
---@param items table[]
---@param opts? Lib.Logview.NormalizeOpts
---@param indent string
---@param out string[]
local function tree_lines(items, opts, indent, out)
  for _, item in ipairs(type(items) == "table" and items or {}) do
    out[#out + 1] = indent .. M.text(tostring(item.label or ""), opts)
    if type(item.children) == "table" then
      tree_lines(item.children, opts, indent .. "  ", out)
    end
  end
  return out
end

--- The lines of one body part.
---@param part Lib.Logview.Body
---@param opts? Lib.Logview.NormalizeOpts
---@param indent? string
---@return string[]
function M.part_lines(part, opts, indent)
  indent = indent or ""
  if part.kind == "pagesource" then
    return M.pagesource_lines(part.value, opts, indent)
  end
  if part.kind == "json" then
    return M.json_lines(part.value, opts, indent)
  end
  if part.kind == "tree" then
    return tree_lines(part.value, opts, indent, {})
  end
  local value = part.value
  -- a stack trace is `{ lines = string[], one_line? }`, the others are the lines
  if part.kind == "stack" and type(value) == "table" then
    value = value.lines
  end
  local out = {}
  for i, l in ipairs(value or {}) do
    out[i] = indent .. M.text(l, opts)
  end
  return out
end

--- One line for an entry's head: kind and text (the time is left out: it is
--- what differs between any two runs).
---@param e Lib.Logview.Entry
---@param opts? Lib.Logview.NormalizeOpts
---@return string
function M.head(e, opts)
  return ("%-6s %s"):format(e.kind or "", M.text(e.text or "", opts))
end

--- An entry in full: the head, then every body part under its label.
---@param e Lib.Logview.Entry
---@param opts? Lib.Logview.NormalizeOpts
---@return string[]
function M.entry_lines(e, opts)
  local out = { M.head(e, opts) }
  local body = e.body or {}
  for _, part in ipairs(body) do
    if #body > 1 then
      out[#out + 1] = "  " .. M.text(part.label or part.kind, opts)
      extend(out, M.part_lines(part, opts, "    "))
    else
      extend(out, M.part_lines(part, opts, "  "))
    end
  end
  return out
end

--- A whole log as one line per entry (heads only: two runs are compared by
--- their flow; two entries are compared in full with `entry_lines`).
---@param doc Lib.Logview.Doc
---@param opts? Lib.Logview.NormalizeOpts
---@return string[]
function M.doc_lines(doc, opts)
  local out = {}
  for i, e in ipairs(doc.entries) do
    out[i] = M.head(e, opts)
  end
  return out
end

return M
