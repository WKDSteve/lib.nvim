---@module 'lib.nvim.pick.core.session'
--- One list being filtered: its items (all at once or as they stream in), the query, and the rows that match,
--- best first. No window and no buffer: whoever draws asks `rows` and is told by `on_update` when to ask again.
---
--- Every change starts a run. Its first slice runs at once, inside the call (a short list is filtered before
--- the key that changed the query returns); the rest follows in slices on the scheduler, so a long list never
--- holds a key back for longer than a slice. A run that is overtaken by the next change just stops.
---
--- A query that can only narrow the previous one (one more character, one more word) looks only at what the
--- previous run found, and at what that run had not reached yet.
---
--- The items are told apart by their index in the session, never by their text.

local fold = require("lib.nvim.pick.core.fold")
local matcher = require("lib.nvim.pick.core.matcher")
local query = require("lib.nvim.pick.core.query")
local scheduler = require("lib.nvim.pick.core.scheduler")
local topk = require("lib.nvim.pick.core.topk")

local M = {}

local is_wide = fold.is_wide

--- Bytes of text (times terms) a run looks at between two looks at the clock. Small enough that a slice
--- overruns its budget by a fraction of a millisecond, large enough that the clock is not the work.
local COST_PER_CHECK = 4096
--- What looking at an item costs besides its length.
local COST_PER_ITEM = 32
--- Entries a re-sort moves between two looks at the clock.
local GROW_PER_CHECK = 512

---@class Lib.Pick.Core.SessionImpl: Lib.Pick.Core.Session
---@field opts Lib.Pick.Core.SessionOpts
---@field sched Lib.Pick.Core.Scheduler
---@field parse_opts Lib.Pick.Core.ParseOpts
---@field matcher_opts Lib.Pick.Core.MatcherOpts
---@field items any[]
---@field owned boolean The item table is the session's own (a caller's table is never appended to).
---@field n integer
---@field texts string[] Text of each item, read when the item is first looked at.
---@field wide boolean[] Whether that text goes beyond ASCII.
---@field q Lib.Pick.Core.Query
---@field m Lib.Pick.Core.Matcher
---@field nterms integer
---@field weight integer What a text that matches costs per byte: the characters of the fuzzy terms.
---@field all boolean Empty query and nothing to rank by: every item is a row, in its own order.
---@field generation integer
---@field run_id integer
---@field task Lib.Pick.Core.Task|nil
---@field cand integer[]|nil Indices to look at first (the previous run's matches and what it had not reached).
---@field cpos integer
---@field lo integer Next index of the plain scan that follows `cand`.
---@field hit_idx integer[]
---@field hit_score integer[]
---@field hit_tie integer[]
---@field nh integer
---@field heap Lib.Pick.Core.TopK
---@field grow { heap: Lib.Pick.Core.TopK, pos: integer }|nil A larger top-K being filled from the matches.
---@field done boolean
---@field mid boolean A slice is looking at items: what it found so far is not written back yet.
---@field closed boolean
local Session = {}
Session.__index = Session

---@param item any
---@return string
local function default_text(item)
  if type(item) == "string" then
    return item
  end
  if type(item) == "table" and item.text ~= nil then
    return tostring(item.text)
  end
  return tostring(item)
end

---@param self Lib.Pick.Core.SessionImpl
---@return Lib.Pick.Core.UpdateInfo
local function info(self)
  return {
    done = self.done and not self.grow,
    matched = self.all and self.n or self.nh,
    total = self.n,
    generation = self.generation,
  }
end

---@param self Lib.Pick.Core.SessionImpl
local function notify(self)
  local on_update = self.opts.on_update
  if on_update and not self.closed then
    on_update(info(self))
  end
end

---A run from scratch over every item.
---@param self Lib.Pick.Core.SessionImpl
local function fresh(self)
  self.cand, self.cpos, self.lo = nil, 1, 1
  self.hit_idx, self.hit_score, self.hit_tie, self.nh = {}, {}, {}, 0
  self.heap = topk.new(self.opts.limit or 300)
  self.grow = nil
  self.mid = false
end

---One slice of the current run.
---@param self Lib.Pick.Core.SessionImpl
---@param run_id integer
---@param over fun(): boolean
---@return boolean done
local function step(self, run_id, over)
  if self.closed or self.run_id ~= run_id then
    return true
  end
  local changed = false
  local nh_before = self.nh

  -- A larger top-K first: the matches are known, they only have to be ordered further down.
  local grow = self.grow
  if grow then
    local heap, pos = grow.heap, grow.pos
    local hit_idx, hit_score, hit_tie, nh = self.hit_idx, self.hit_score, self.hit_tie, self.nh
    local stop = false
    while pos <= nh and not stop do
      local to = math.min(pos + GROW_PER_CHECK - 1, nh)
      for h = pos, to do
        heap:push(hit_idx[h], hit_score[h], hit_tie[h])
      end
      pos = to + 1
      stop = pos <= nh and over()
    end
    grow.pos = pos
    if pos <= nh then
      return false
    end
    self.heap = heap
    self.grow = nil
    changed = true
  end

  local items, texts, wide = self.items, self.texts, self.wide
  local m, heap = self.m, self.heap
  local text_of = self.opts.text or default_text
  local boost = self.opts.boost
  local hit_idx, hit_score, hit_tie, nh = self.hit_idx, self.hit_score, self.hit_tie, self.nh
  local cand, cpos = self.cand, self.cpos
  local ncand = cand and #cand or 0
  local lo = self.lo
  local per_byte, per_hit_byte = self.nterms, self.weight
  local cost = 0
  local finished = false
  self.mid = true
  while true do
    local idx
    if cpos <= ncand then
      ---@cast cand integer[]
      idx = cand[cpos]
      cpos = cpos + 1
    elseif lo <= self.n then
      idx = lo
      lo = lo + 1
    else
      finished = true
      break
    end
    local item = items[idx]
    local text = texts[idx]
    if text == nil then
      text = text_of(item)
      if type(text) ~= "string" then
        text = tostring(text)
      end
      texts[idx] = text
    end
    local w = wide[idx]
    if w == nil then
      w = is_wide(text)
      wide[idx] = w
    end
    local score, tie = m:match(text, item, w)
    if score then
      ---@cast tie integer
      if boost then
        local extra = boost(item)
        if extra then
          score = score + extra
        end
      end
      nh = nh + 1
      hit_idx[nh], hit_score[nh], hit_tie[nh] = idx, score, tie
      if heap:push(idx, score, tie) then
        changed = true
      end
      cost = cost + #text * per_hit_byte
    end
    cost = cost + #text * per_byte + COST_PER_ITEM
    if cost >= COST_PER_CHECK then
      cost = 0
      if over() then
        break
      end
    end
  end
  self.cpos, self.lo, self.nh = cpos, lo, nh
  self.mid = false
  if finished then
    self.done = true
    self.cand = nil
    self.cpos = 1
  end
  if changed or finished or nh ~= nh_before then
    notify(self)
  end
  -- `on_update` may have started the next run: then this one is over either way
  return finished or self.run_id ~= run_id
end

---The step as the scheduler's task: a step that fails (a `text`, `boost` or `on_update` of the caller raised)
---ends the run, so the session does not stay busy for ever; the scheduler reports the error. What the run had
---found stays if only `on_update` failed.
---@param self Lib.Pick.Core.SessionImpl
---@param run_id integer
---@return Lib.Pick.Core.Task
local function add_task(self, run_id)
  return self.sched:add(function(over)
    local ok, done = pcall(step, self, run_id, over)
    if not ok then
      if self.run_id == run_id then
        if self.mid then
          -- a `text` or `boost` raised in the middle of a slice: the rows it had found are in the heap but
          -- not in the list of matches. Such a run has no result; whatever comes next starts from scratch.
          fresh(self)
        end
        self.done = true
        self.grow = nil
      end
      error(done, 0)
    end
    return done
  end)
end

---Tell `on_update` now, by way of the scheduler: an `on_update` that raises is reported like a failing step.
---@param self Lib.Pick.Core.SessionImpl
local function notify_now(self)
  if self.opts.on_update and not self.closed then
    self.sched:run(self.sched:add(function()
      notify(self)
      return true
    end))
  end
end

---Hand the run to the scheduler and do its first slice now.
---@param self Lib.Pick.Core.SessionImpl
local function start(self)
  if self.task then
    self.task:cancel()
    self.task = nil
  end
  self.run_id = self.run_id + 1
  if self.all then
    self.done = true
    notify_now(self)
    return
  end
  self.done = false
  local task = add_task(self, self.run_id)
  self.task = task
  self.sched:run(task, self.opts.budget_ms)
end

---@param self Lib.Pick.Core.SessionImpl
---@param q Lib.Pick.Core.Query
local function use_query(self, q)
  self.q = q
  self.m = matcher.new(q, self.matcher_opts)
  local nterms = 0
  for _, set in ipairs(q.sets) do
    nterms = nterms + #set
  end
  self.nterms = nterms > 0 and nterms or 1
  -- a text that matches a fuzzy term is aligned against it: text times term, not just the text
  local weight = 0
  for _, set in ipairs(q.sets) do
    for _, term in ipairs(set) do
      weight = weight + (term.typ == "fuzzy" and term.n or 1)
    end
  end
  self.weight = weight
  self.all = q.empty and self.opts.boost == nil
end

---Replace the items.
---@param items any[]
function Session:set_items(items)
  if type(items) ~= "table" then
    error("lib.nvim.pick.core: set_items expects a list, got " .. type(items), 2)
  end
  self.items = items
  self.owned = false
  self.n = #items
  self.texts, self.wide = {}, {}
  self.generation = self.generation + 1
  fresh(self)
  start(self)
end

---Add items to the end (a source that streams). The run in progress goes on to them; a finished one resumes.
---@param batch any[]
function Session:append(batch)
  if type(batch) ~= "table" then
    error("lib.nvim.pick.core: append expects a list, got " .. type(batch), 2)
  end
  local count = #batch
  if count == 0 then
    return
  end
  if not self.owned then
    -- never grow a table the caller handed in
    local copy, source = {}, self.items
    for i = 1, self.n do
      copy[i] = source[i]
    end
    self.items = copy
    self.owned = true
  end
  local items, n = self.items, self.n
  for i = 1, count do
    items[n + i] = batch[i]
  end
  self.n = n + count
  if self.all then
    notify_now(self)
  elseif self.done then
    start(self)
  end
end

---@param text string
---@return Lib.Pick.Core.Query
function Session:set_query(text)
  if type(text) ~= "string" then
    error("lib.nvim.pick.core: set_query expects a string, got " .. type(text), 2)
  end
  local old = self.q
  local q = query.parse(text, self.parse_opts)
  if q.key == old.key then
    -- the same search, typed differently (a blank more, another line number): nothing to redo
    self.q.raw, self.q.location = q.raw, q.location
    return self.q
  end
  local narrow = not old.empty and not self.all and query.narrows(q, old)
  local prev_hits, prev_nh = self.hit_idx, self.nh
  local prev_cand, prev_cpos, prev_lo = self.cand, self.cpos, self.lo
  use_query(self, q)
  self.generation = self.generation + 1
  fresh(self)
  if narrow and not self.all then
    -- what the last run found, then what it had not looked at yet
    local cand = prev_hits
    for i = prev_nh + 1, #cand do
      cand[i] = nil
    end
    if prev_cand then
      local k = prev_nh
      for i = prev_cpos, #prev_cand do
        k = k + 1
        cand[k] = prev_cand[i]
      end
    end
    self.cand, self.cpos, self.lo = cand, 1, prev_lo
  end
  start(self)
  return q
end

---@return Lib.Pick.Core.Query
function Session:query()
  return self.q
end

---The rows `from..to` of the result, best first, as far as they are known by now.
---@param from? integer Default 1.
---@param to? integer Default: the top-K limit.
---@return any[] items, integer[] idx
function Session:rows(from, to)
  from = math.max(1, from or 1)
  local out, out_idx = {}, {}
  local items = self.items
  if self.all then
    to = math.min(to or (self.opts.limit or 300), self.n)
    for i = from, to do
      out[#out + 1] = items[i]
      out_idx[#out_idx + 1] = i
    end
    return out, out_idx
  end
  local heap = self.heap
  to = to or heap.k
  if to > heap.k and self.nh > heap.k and not self.grow then
    -- further down than what is kept in order: order more, in slices
    local k = math.max(to, heap.k * 2)
    self.grow = { heap = topk.new(k), pos = 1 }
    if self.done then
      self.task = add_task(self, self.run_id)
    end
  end
  local sorted = heap:sorted()
  for i = from, math.min(to, #sorted) do
    local idx = sorted[i]
    out[#out + 1] = items[idx]
    out_idx[#out_idx + 1] = idx
  end
  return out, out_idx
end

---@return integer matched, integer total
function Session:count()
  return self.all and self.n or self.nh, self.n
end

---@param idx integer
---@return any
function Session:item(idx)
  return self.items[idx]
end

---Whether a run is still looking at items (or ordering more rows).
---@return boolean
function Session:busy()
  return not self.done or self.grow ~= nil
end

---Where the query matches the item `idx`: byte ranges per field, see Lib.Pick.Core.Matcher.
---@param idx integer
---@return table<string, integer[][]>
function Session:positions(idx)
  local item = self.items[idx]
  if item == nil then
    return {}
  end
  local text = self.texts[idx]
  if text == nil then
    text = (self.opts.text or default_text)(item)
    if type(text) ~= "string" then
      text = tostring(text)
    end
  end
  return self.m:positions(text, item)
end

---Finish the run now instead of in slices.
---@param timeout_ms? number Default 10000.
---@return boolean done False when the time ran out first.
function Session:sync(timeout_ms)
  local now = vim.uv.hrtime
  local give_up = now() + (timeout_ms or 10000) * 1e6
  while self:busy() and self.task do
    self.sched:run(self.task, 50)
    if self.task.done and self:busy() then
      return false -- the step failed
    end
    if now() >= give_up then
      return false
    end
  end
  return not self:busy()
end

---Stop and forget everything. A closed session answers no rows and calls `on_update` no more.
function Session:close()
  self.closed = true
  if self.task then
    self.task:cancel()
    self.task = nil
  end
  self.items, self.texts, self.wide = {}, {}, {}
  self.n = 0
  fresh(self)
  self.done = true
end

---@param opts? Lib.Pick.Core.SessionOpts
---@return Lib.Pick.Core.Session
function M.new(opts)
  opts = opts or {}
  if type(opts) ~= "table" then
    error("lib.nvim.pick.core: new expects a table of options, got " .. type(opts), 2)
  end
  for _, name in ipairs({ "text", "boost", "on_update" }) do
    if opts[name] ~= nil and type(opts[name]) ~= "function" then
      error(("lib.nvim.pick.core: opts.%s must be a function"):format(name), 2)
    end
  end
  if opts.limit ~= nil and (type(opts.limit) ~= "number" or opts.limit < 1) then
    error("lib.nvim.pick.core: opts.limit must be a positive number", 2)
  end
  if opts.fields ~= nil and type(opts.fields) ~= "table" then
    error("lib.nvim.pick.core: opts.fields must be a table of functions", 2)
  end
  local self = setmetatable({}, Session)
  self.opts = opts
  self.sched = opts.scheduler or scheduler.shared()
  local field_names = vim.tbl_keys(opts.fields or {})
  table.sort(field_names)
  self.parse_opts = {
    fields = field_names,
    location = opts.location,
    case = opts.case,
    normalize = opts.normalize,
    fuzzy = opts.fuzzy,
  }
  self.matcher_opts = { scheme = opts.scheme, fields = opts.fields }
  self.items, self.owned, self.n = {}, true, 0
  self.texts, self.wide = {}, {}
  self.generation, self.run_id = 0, 0
  self.closed = false
  self.done = true
  use_query(self, query.parse("", self.parse_opts))
  fresh(self)
  return self
end

return M
