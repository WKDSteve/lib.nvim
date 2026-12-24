---@module 'lib.nvim.pick.core.scheduler'
--- Background work in slices: every task does a part of its work, then the editor gets its turn (keys, redraw),
--- then the next slice. One tick may take `budget_ms` in all, whatever the number of tasks, so two open lists
--- do not take twice the time between two keys.
---
--- A task is a step function `step(over) -> done`: it works until `over()` answers true (the time of this
--- slice is up) and returns true when nothing is left. It asks `over()` as often as it can afford: what it does
--- between two calls is what a slice overruns by at worst.
---
--- The slices are chained with `vim.schedule`, one at a time. In an editor with a UI a key typed meanwhile is
--- handled between two slices. Not so inside `vim.wait`, where the whole chain runs through: time a list there
--- and it looks like one long stall (README.md, "Measured", says how it is timed instead).

local M = {}

---@class Lib.Pick.Core.TaskImpl: Lib.Pick.Core.Task
---@field step Lib.Pick.Core.Step
---@field queued boolean

---@class Lib.Pick.Core.SchedulerImpl: Lib.Pick.Core.Scheduler
---@field tasks Lib.Pick.Core.TaskImpl[]
---@field armed boolean A tick is on its way.
---@field ticking boolean A tick is running: a step that lets the event loop run must not start another.
---@field now fun(): number
---@field defer fun(fn: fun())
---@field on_error? fun(err: string)
local Scheduler = {}
Scheduler.__index = Scheduler

---@return number
local function hr_now()
  return vim.uv.hrtime() / 1e6
end

---@param task Lib.Pick.Core.TaskImpl
local function cancel(task)
  task.done = true
end

---Report a failure of a caller's function: to `on_error`, else as an error on the main loop.
---@param err any
function Scheduler:report(err)
  local message = type(err) == "string" and err or vim.inspect(err)
  if self.on_error then
    -- a reporter that fails itself must not stop the tick
    pcall(self.on_error, message)
  else
    -- on the main loop and outside of the tick, so the other tasks have had their slice
    self.defer(function()
      error("lib.nvim.pick.core: a step failed: " .. message, 0)
    end)
  end
end

---One slice of `task` that ends at `deadline`.
---@param self Lib.Pick.Core.SchedulerImpl
---@param task Lib.Pick.Core.TaskImpl
---@param deadline number
local function slice(self, task, deadline)
  local now = self.now
  local ok, done = pcall(task.step, function()
    return now() >= deadline
  end)
  if not ok then
    task.done = true
    self:report(done)
  elseif done then
    task.done = true
  end
end

---@param self Lib.Pick.Core.SchedulerImpl
local function arm(self)
  if self.armed then
    return
  end
  self.armed = true
  self.defer(function()
    self.armed = false
    self:tick()
  end)
end

---Run one slice of every task within the budget and plan the next tick if work is left.
function Scheduler:tick()
  if self.ticking then
    -- a step of the tick that is running let the event loop run; that tick plans the next one itself
    return
  end
  self.ticking = true
  local tasks = self.tasks
  local start = self.now()
  local finish = start + self.budget_ms
  -- every task gets an equal share of what is left when its turn comes
  local i = 1
  while i <= #tasks do
    local task = tasks[i]
    if not task.done then
      local t = self.now()
      local left = #tasks - i + 1
      local share = (finish - t) / left
      slice(self, task, t + (share > 0 and share or 0))
    end
    if task.done then
      task.queued = false
      table.remove(tasks, i)
    else
      i = i + 1
    end
  end
  self.ticking = false
  local took = self.now() - start
  local stats = self.stats
  stats.ticks = stats.ticks + 1
  stats.last_ms = took
  if took > stats.max_ms then
    stats.max_ms = took
  end
  if #tasks > 0 then
    arm(self)
  end
end

---@param step Lib.Pick.Core.Step
---@return Lib.Pick.Core.Task
function Scheduler:add(step)
  ---@type Lib.Pick.Core.TaskImpl
  local task = { step = step, done = false, queued = true, cancel = cancel }
  self.tasks[#self.tasks + 1] = task
  arm(self)
  return task
end

---One slice of `task` right now, inside the caller's own turn (the first slice of a run: a short list is
---done before the key that asked for it returns).
---@param task Lib.Pick.Core.Task
---@param budget_ms? number Default: the scheduler's budget.
---@return boolean done
function Scheduler:run(task, budget_ms)
  ---@cast task Lib.Pick.Core.TaskImpl
  if not task.done then
    slice(self, task, self.now() + (budget_ms or self.budget_ms))
  end
  return task.done
end

---Run every task to its end, now. For specs and for callers that want an answer, not a list that fills.
---@param timeout_ms? number Default 10000.
---@return boolean done False when the time ran out first.
function Scheduler:drain(timeout_ms)
  if self.ticking then
    return false -- called from a step: its tick cannot finish from in here
  end
  local give_up = self.now() + (timeout_ms or 10000)
  while #self.tasks > 0 do
    if self.now() >= give_up then
      return false
    end
    self:tick()
  end
  return true
end

---@return boolean
function Scheduler:idle()
  return #self.tasks == 0
end

---@param opts? Lib.Pick.Core.SchedulerOpts
---@return Lib.Pick.Core.Scheduler
function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Scheduler)
  self.budget_ms = opts.budget_ms or 6
  self.now = opts.now or hr_now
  self.defer = opts.defer or vim.schedule
  self.on_error = opts.on_error
  self.tasks = {}
  self.armed = false
  self.ticking = false
  self.stats = { ticks = 0, last_ms = 0, max_ms = 0 }
  return self
end

---@type Lib.Pick.Core.Scheduler|nil
local shared

---The scheduler every session uses unless it is given its own: one budget for all lists.
---@return Lib.Pick.Core.Scheduler
function M.shared()
  shared = shared or M.new()
  return shared
end

return M
