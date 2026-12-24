---@module 'lib.nvim.pick.core'
--- The part of a picker that needs no window: take a query apart, match it against a list, keep the best rows
--- in order, and do all of that in slices so that typing stays smooth on a long list. No `vim.api` call
--- anywhere below this module; a prompt, a list window and a preview are the business of whoever draws
--- (`pickers.nvim`'s native engine, a tree's filter line, a headless script).
---
---```lua
--- local core = require("lib.nvim.pick.core")
---
--- -- a list that is filtered while the user types
--- local s = core.new({
---   scheme = "path",                         -- rank like `fzf --scheme=path`
---   location = true,                         -- `init.lua:12` names a line
---   fields = { ext = function(path) return path:match("%.(%w+)$") end },
---   on_update = function(info) draw(s:rows(1, 40), info.matched, info.total) end,
--- })
--- s:set_items(paths)                         -- or s:append(batch) as a finder streams
--- s:set_query("lib nvim 'pick ext:lua")
--- local items, idx = s:rows(1, 40)           -- best first
--- local marks = s:positions(idx[1]).text     -- byte ranges to highlight, for the rows that are drawn
---
--- -- one answer, now
--- local hits = core.filter(names, "^foo | bar$")
---```
---
--- The query syntax is fzf's extended search mode; see `query.lua`. Scores and order follow fzf v0.73.1.
--- See README.md and @types/init.lua for Lib.Pick.Core.*.

require("lib.nvim.pick.core.@types")

local matcher = require("lib.nvim.pick.core.matcher")
local query = require("lib.nvim.pick.core.query")
local scheduler = require("lib.nvim.pick.core.scheduler")
local session = require("lib.nvim.pick.core.session")

local M = {}

---A list to filter: see Lib.Pick.Core.Session.
---@param opts? Lib.Pick.Core.SessionOpts
---@return Lib.Pick.Core.Session
function M.new(opts)
  return session.new(opts)
end

---Take a query apart without matching anything.
---@param text string
---@param opts? Lib.Pick.Core.ParseOpts
---@return Lib.Pick.Core.Query
function M.parse(text, opts)
  return query.parse(text, opts)
end

---A matcher for single texts: `m:match(text)` answers a score (or nil), `m:positions(text)` the matched bytes.
---@param q string|Lib.Pick.Core.Query
---@param opts? Lib.Pick.Core.MatcherOpts|Lib.Pick.Core.ParseOpts
---@return Lib.Pick.Core.Matcher
function M.matcher(q, opts)
  opts = opts or {}
  if type(q) == "string" then
    local parse_opts = vim.tbl_extend("force", {}, opts)
    ---@cast opts Lib.Pick.Core.MatcherOpts
    if opts.fields and not vim.islist(opts.fields) then
      parse_opts.fields = vim.tbl_keys(opts.fields)
    end
    q = query.parse(q, parse_opts)
  end
  ---@cast opts Lib.Pick.Core.MatcherOpts
  return matcher.new(q, { scheme = opts.scheme, fields = opts.fields })
end

---Filter a list in one go: the matching items, best first. For a list short enough to wait for (a few
---thousand items take a few milliseconds); a list a user types into wants `M.new`.
---
---It runs to the end however long that takes, unless `opts.timeout_ms` is given: then the third value says
---whether the answer is the whole one. A `text`, `boost` or field that raises is raised here.
---@param items any[]
---@param text string
---@param opts? Lib.Pick.Core.FilterOpts `limit` defaults to the whole list here.
---@return any[] items, integer[] idx, boolean complete
function M.filter(items, text, opts)
  if type(items) ~= "table" then
    error("lib.nvim.pick.core: filter expects a list, got " .. type(items), 2)
  end
  if type(text) ~= "string" then
    error("lib.nvim.pick.core: filter expects the query as a string, got " .. type(text), 2)
  end
  local o = vim.tbl_extend("force", {}, opts or {})
  o.limit = o.limit or math.max(1, #items)
  o.on_update = nil
  local timeout_ms = o.timeout_ms
  o.timeout_ms = nil
  if timeout_ms ~= nil and (type(timeout_ms) ~= "number" or timeout_ms < 0) then
    error("lib.nvim.pick.core: filter: opts.timeout_ms must be a number", 2)
  end
  -- a scheduler of its own that never defers: the run is finished before this returns
  ---@type string|nil
  local failed
  o.scheduler = scheduler.new({
    defer = function() end,
    on_error = function(err)
      failed = failed or err
    end,
  })
  local ok, s = pcall(session.new, o)
  if not ok then
    error(s, 2)
  end
  s:set_query(text)
  s:set_items(items)
  local complete = s:sync(timeout_ms or math.huge)
  if failed then
    s:close()
    error("lib.nvim.pick.core: filter: " .. failed, 2)
  end
  local out, idx = s:rows(1, o.limit)
  s:close()
  return out, idx, complete
end

---The scheduler the sessions share (its `stats` say how long the slices took).
---@return Lib.Pick.Core.Scheduler
function M.scheduler()
  return scheduler.shared()
end

return M
