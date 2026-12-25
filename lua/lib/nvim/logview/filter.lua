---@module 'lib.nvim.logview.filter'
--- The filter stack of a reading copy (`gf` add, `gF` drop the last, `g0` clear).
---
--- With pickers.nvim the stack is `pickers.refine`'s: fields `level`, `source`,
--- `dir`, `text` and `corr`, a substring or a `/pattern/`, negation in the
--- prompt. Without it a small stand-in with the same handle filters by text
--- only (`!` in front excludes). Both answer the same methods, so the view does
--- not care which one it holds.
---
--- With data.nvim there is one field more, `json`: the leaves of the entry's
--- JSON bodies as data.nvim's `:JSON lines` (and `:JSON filter`) show them, one
--- `path: value` line each (`value.error: no such element`). A clause matches
--- the path, the value or both (`/status: 5%d%d/` is a Lua pattern; the lines
--- are one text, so `^` is its start, not a line's). The stand-in takes it as
--- `json:<term>`.
---
--- The items filtered are the view's `{ pos, e }` pairs (position in the doc
--- and entry); the fields read the entry.

require("lib.nvim.logview.@types")

local M = {}

---@class Lib.Logview.View.FilterItem
---@field pos integer  position of the entry in `doc.entries`
---@field e Lib.Logview.Entry

---@class Lib.Logview.View.Clause
---@field field string
---@field mode "substr"|"regex"
---@field term string
---@field negate boolean

---@class Lib.Logview.View.Filter
---@field stack Lib.Logview.View.Clause[]
---@field fields table<string, fun(item: Lib.Logview.View.FilterItem): string|nil>
---@field kind "refine"|"text"  pickers.refine, or the stand-in
---@field is_active fun(self: Lib.Logview.View.Filter): boolean
---@field apply fun(self: Lib.Logview.View.Filter, items: Lib.Logview.View.FilterItem[]): Lib.Logview.View.FilterItem[]
---@field pop fun(self: Lib.Logview.View.Filter)
---@field clear fun(self: Lib.Logview.View.Filter)
---@field prompt fun(self: Lib.Logview.View.Filter, on_change?: fun(stack: Lib.Logview.View.Clause[]), on_done?: fun())

--- Leaves of one entry's JSON bodies that the `json` field reads; a response of
--- thousands of leaves is data, its first ones are where an error stands.
M.MAX_JSON_LEAVES = 2000

--- Bytes of one `path: value` line the `json` field reads: a leaf may be a
--- file sent as base64 (half a megabyte), and the field is lowered and searched
--- for every entry on every rebuild of the filter.
M.MAX_JSON_LINE_BYTES = 1000

---@type table<Lib.Logview.Entry, string|false>
local json_cache = setmetatable({}, { __mode = "k" })

--- The `json` field's text of entry `e`: the `path: value` lines of its JSON
--- bodies (data.nvim's renderer), one string joined by newlines; nil when it
--- has none; each line cut at `MAX_JSON_LINE_BYTES`. Kept per entry (weak),
--- the filter runs on every rebuild.
---@param render fun(value: any, mode: string): string[]|nil
---@param e Lib.Logview.Entry
---@return string|nil
local function json_text(render, e)
  local hit = json_cache[e]
  if hit ~= nil then
    return hit or nil
  end
  local cut = require("lib.lua.logview.export").cut
  local out = {}
  for _, b in ipairs(e.body or {}) do
    if b.kind == "json" and #out < M.MAX_JSON_LEAVES then
      local ok, lines = pcall(render, b.value, "lines")
      if ok and type(lines) == "table" then
        for _, l in ipairs(lines) do
          if #out >= M.MAX_JSON_LEAVES then
            break
          end
          out[#out + 1] = type(l) == "string" and cut(l, M.MAX_JSON_LINE_BYTES) or tostring(l)
        end
      end
    end
  end
  local text = #out > 0 and table.concat(out, "\n") or false
  json_cache[e] = text
  return text or nil
end

--- data.nvim's JSON renderer, or nil when data.nvim is not installed.
---@return (fun(value: any, mode: string): string[]|nil)|nil
function M.json_renderer()
  local ok, fmt = pcall(require, "data.format.json")
  if ok and type(fmt) == "table" and type(fmt.render) == "function" then
    return fmt.render
  end
  return nil
end

--- The fields of an entry the filter reads.
---@param level_of fun(e: Lib.Logview.Entry): string|nil  the level `]e` uses
---@param tag_of fun(e: Lib.Logview.Entry): string|nil  the file tag of a merged view
---@return table<string, fun(item: Lib.Logview.View.FilterItem): string|nil>
function M.fields(level_of, tag_of)
  local fields = {
    level = function(it)
      return level_of(it.e)
    end,
    source = function(it)
      local tag = tag_of(it.e)
      local src = it.e.source
      if tag and src then
        return tag .. " " .. src
      end
      return tag or src
    end,
    dir = function(it)
      local e = it.e
      return e.dir or (e.kind == "REQ" and "request") or (e.kind == "RESP" and "response") or nil
    end,
    text = function(it)
      local e = it.e
      return (e.kind ~= "" and (e.kind .. " ") or "") .. e.text
    end,
    corr = function(it)
      local corr = it.e.corr
      if not corr then
        return nil
      end
      local keys = {}
      for k in pairs(corr) do
        keys[#keys + 1] = k
      end
      table.sort(keys)
      local parts = {}
      for i, k in ipairs(keys) do
        parts[i] = k .. "=" .. tostring(corr[k])
      end
      return table.concat(parts, " ")
    end,
  }
  local render = M.json_renderer()
  if render then
    fields.json = function(it)
      return json_text(render, it.e)
    end
  end
  return fields
end

--- Whether one clause lets a value through (the semantics of `pickers.refine`).
---@param c Lib.Logview.View.Clause
---@param value string|nil
---@return boolean
local function matches(c, value)
  local hit = false
  if value ~= nil then
    if c.mode == "regex" then
      local ok, found = pcall(string.find, value, c.term)
      hit = ok and found ~= nil
    else
      hit = value:lower():find(c.term:lower(), 1, true) ~= nil
    end
  end
  if c.negate then
    return not hit
  end
  return hit
end

--- One line for the stack: `level~error · ¬text~heartbeat` ("" when empty).
---@param stack Lib.Logview.View.Clause[]
---@return string
function M.summary(stack)
  local parts = {}
  for _, c in ipairs(stack) do
    parts[#parts + 1] = (c.negate and "¬" or "")
      .. c.field
      .. (c.mode == "regex" and "=~" or "~")
      .. c.term
  end
  return table.concat(parts, " · ")
end

--- Input -> clause of the stand-in: `/…/` a Lua pattern, `!` in front excludes,
--- `json:` in front (when `json` is a field) reads the JSON bodies.
---@param raw string
---@param has_json? boolean  the `json` field is there (data.nvim)
---@return Lib.Logview.View.Clause|nil
function M.parse_text(raw, has_json)
  local negate = false
  if raw:sub(1, 1) == "!" then
    negate = true
    raw = raw:sub(2)
  end
  local field = "text"
  if has_json and raw:sub(1, 5) == "json:" then
    field = "json"
    raw = raw:sub(6)
  end
  if raw == "" then
    return nil
  end
  local rx = raw:match("^/(.+)/$")
  return { field = field, mode = rx and "regex" or "substr", term = rx or raw, negate = negate }
end

--- The stand-in handle without pickers.nvim: text only.
---@param fields table<string, fun(item: Lib.Logview.View.FilterItem): string|nil>
---@return Lib.Logview.View.Filter
local function text_filter(fields)
  local h = { stack = {}, fields = fields, kind = "text" }
  function h.is_active(self)
    return #self.stack > 0
  end
  function h.apply(self, items)
    if #self.stack == 0 then
      return items
    end
    local out = {}
    for _, it in ipairs(items) do
      local keep = true
      for _, c in ipairs(self.stack) do
        local f = self.fields[c.field]
        if f and not matches(c, f(it)) then
          keep = false
          break
        end
      end
      if keep then
        out[#out + 1] = it
      end
    end
    return out
  end
  function h.pop(self)
    self.stack[#self.stack] = nil
  end
  function h.clear(self)
    self.stack = {}
  end
  function h.prompt(self, on_change, on_done)
    local has_json = self.fields.json ~= nil
    local prompt = has_json
        and "filter text (/…/ = pattern, ! in front = exclude, json: = the JSON bodies): "
      or "filter text (/…/ = pattern, ! in front = exclude): "
    vim.ui.input({ prompt = prompt }, function(raw)
      local c = raw and M.parse_text(raw, has_json)
      if c then
        self.stack[#self.stack + 1] = c
        if on_change then
          on_change(self.stack)
        end
      end
      if on_done then
        on_done()
      end
    end)
  end
  return h
end

--- A new, empty filter: pickers.refine when installed, else the text-only stand-in.
---@param fields table<string, fun(item: Lib.Logview.View.FilterItem): string|nil>
---@return Lib.Logview.View.Filter
function M.new(fields)
  local ok, refine = pcall(require, "pickers.refine")
  if ok and type(refine) == "table" and type(refine.new) == "function" then
    local made, h = pcall(refine.new, { fields = fields })
    if made and type(h) == "table" then
      h.kind = "refine"
      return h --[[@as Lib.Logview.View.Filter]]
    end
  end
  return text_filter(fields)
end

return M
