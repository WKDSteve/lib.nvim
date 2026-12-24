-- TESTS/pick_core_scheduler_spec.lua — lib.nvim.pick.core.scheduler: work in slices with one budget per tick
--
-- Clock and "run this later" are given in, so nothing here depends on how fast or how busy the host is: the
-- clock is a number the steps advance themselves, and deferred functions wait in a list the spec runs.

return function(H)
  local scheduler = require("lib.nvim.pick.core.scheduler")

  ---A scheduler on a clock of its own. `pump()` runs what was deferred, one round.
  local function setup(opts)
    local env = { t = 0, later = {} }
    opts = opts or {}
    opts.now = function()
      return env.t
    end
    opts.defer = function(fn)
      env.later[#env.later + 1] = fn
    end
    env.s = scheduler.new(opts)
    function env.pump()
      local run = env.later
      env.later = {}
      for _, fn in ipairs(run) do
        fn()
      end
      return #run
    end
    ---A step that needs `units` of work of 1 ms each and asks the clock after every one.
    function env.work(units, log)
      local left = units
      return function(over)
        while left > 0 do
          left = left - 1
          env.t = env.t + 1
          if log then
            log[#log + 1] = env.t
          end
          if left > 0 and over() then
            return false
          end
        end
        return true
      end
    end
    return env
  end

  -- ── one task: slices of the budget, the editor in between ────────────────────────────────────────────────
  do
    local env = setup({ budget_ms = 5 })
    local task = env.s:add(env.work(12))
    H.eq(task.done, false, "adding runs nothing")
    H.eq(env.t, 0)
    H.eq(#env.later, 1, "one tick is on its way")
    H.eq(env.s:idle(), false)
    env.pump()
    H.eq(env.t, 5, "the first slice stops at the budget")
    H.eq(task.done, false)
    H.eq(#env.later, 1, "and the next tick is planned, once")
    env.pump()
    H.eq(env.t, 10)
    env.pump()
    H.eq(env.t, 12, "the last slice ends with the work")
    H.eq(task.done, true)
    H.eq(env.s:idle(), true)
    H.eq(#env.later, 0, "no tick without work")
    H.eq(env.s.stats.ticks, 3)
    H.eq(env.s.stats.max_ms, 5)
    H.eq(env.s.stats.last_ms, 2)
  end

  -- ── several tasks share the budget of a tick ─────────────────────────────────────────────────────────────
  do
    local env = setup({ budget_ms = 6 })
    local a, b, c = {}, {}, {}
    env.s:add(env.work(100, a))
    env.s:add(env.work(100, b))
    env.s:add(env.work(100, c))
    H.eq(#env.later, 1, "three tasks, one tick")
    env.pump()
    H.eq(env.t, 6, "a tick with three tasks takes one budget, not three")
    H.eq(#a, 2, "each got its share")
    H.eq(#b, 2)
    H.eq(#c, 2)
    env.pump()
    H.eq(env.t, 12)
    H.eq(env.s.stats.max_ms, 6)
  end
  do
    -- a task that finishes early leaves its time to the others; one that overruns does not starve them
    local env = setup({ budget_ms = 6 })
    local b = {}
    env.s:add(env.work(1))
    env.s:add(env.work(100, b))
    env.pump()
    H.eq(env.t, 6)
    H.eq(#b, 5, "the second task got what the first left")
    local env2 = setup({ budget_ms = 4 })
    local ran = false
    env2.s:add(function()
      env2.t = env2.t + 50 -- never asks the clock
      return false
    end)
    env2.s:add(function()
      ran = true
      return true
    end)
    env2.pump()
    H.eq(ran, true, "a task behind one that overran still gets its turn in the tick")
    H.eq(env2.s.stats.max_ms, 50, "and the overrun shows in the stats")
  end

  -- ── a step is told when its slice is over ────────────────────────────────────────────────────────────────
  do
    local env = setup({ budget_ms = 3 })
    local seen = {}
    env.s:add(function(over)
      seen[#seen + 1] = over()
      env.t = env.t + 2
      seen[#seen + 1] = over()
      env.t = env.t + 1
      seen[#seen + 1] = over()
      return true
    end)
    env.pump()
    H.eq(vim.inspect(seen), vim.inspect({ false, false, true }), "over() turns true at the budget")
  end

  -- ── cancel ───────────────────────────────────────────────────────────────────────────────────────────────
  do
    local env = setup({ budget_ms = 5 })
    local log = {}
    local task = env.s:add(env.work(100, log))
    env.pump()
    H.eq(#log, 5)
    task:cancel()
    H.eq(task.done, true)
    env.pump()
    H.eq(#log, 5, "a cancelled task does not run again")
    H.eq(env.s:idle(), true)
    H.eq(#env.later, 0)
    -- cancelled before its first slice
    local never = false
    local t2 = env.s:add(function()
      never = true
      return true
    end)
    t2:cancel()
    env.pump()
    H.eq(never, false, "cancelled before it ran: never runs")
    -- cancelling twice, or a finished task, is fine
    t2:cancel()
    task:cancel()
  end

  -- ── a task added by a step joins the same tick; one added later arms a new one ───────────────────────────
  do
    local env = setup({ budget_ms = 5 })
    local order = {}
    env.s:add(function()
      order[#order + 1] = "a"
      env.s:add(function()
        order[#order + 1] = "b"
        return true
      end)
      return true
    end)
    env.pump()
    H.eq(table.concat(order), "ab")
    H.eq(env.s:idle(), true)
    env.s:add(function()
      order[#order + 1] = "c"
      return true
    end)
    H.eq(#env.later, 1)
    env.pump()
    H.eq(table.concat(order), "abc")
  end

  -- ── run: a slice now, inside the caller's turn ───────────────────────────────────────────────────────────
  do
    local env = setup({ budget_ms = 5 })
    local log = {}
    local task = env.s:add(env.work(9, log))
    H.eq(env.s:run(task), false, "not done after one slice")
    H.eq(#log, 5, "the scheduler's budget by default")
    H.eq(env.s:run(task, 2), false)
    H.eq(#log, 7, "or the one given")
    H.eq(env.s:run(task, 100), true)
    H.eq(#log, 9)
    H.eq(env.s:run(task), true, "a finished task stays finished")
    H.eq(#log, 9)
    env.pump()
    H.eq(env.s:idle(), true, "the tick that was planned finds nothing to do")
    H.eq(#log, 9)
  end

  -- ── a step that fails ────────────────────────────────────────────────────────────────────────────────────
  do
    local errors = {}
    local env = setup({
      budget_ms = 5,
      on_error = function(err)
        errors[#errors + 1] = err
      end,
    })
    local other = {}
    local bad = env.s:add(function()
      error("boom")
    end)
    env.s:add(env.work(7, other))
    env.pump()
    H.eq(#errors, 1, "the failure is reported")
    H.ok(errors[1]:find("boom", 1, true), errors[1])
    H.eq(bad.done, true, "the failed task is over")
    H.ok(#other > 0, "the other task had its slice in the same tick")
    env.pump()
    H.eq(#other, 7, "and goes on")
    H.eq(#errors, 1, "the failed step is not called again")
    -- an error that is no string
    env.s:add(function()
      error({ code = 7 })
    end)
    env.pump()
    H.ok(errors[2]:find("code = 7", 1, true), errors[2])

    -- without on_error the failure is raised later, outside the tick, with the module's name
    local env2 = setup({ budget_ms = 5 })
    env2.s:add(function()
      error("kaputt")
    end)
    local ok = pcall(env2.pump)
    H.eq(ok, true, "the tick itself does not fail")
    H.eq(#env2.later, 1, "the error waits for the main loop")
    local ok2, err = pcall(env2.pump)
    H.eq(ok2, false)
    H.ok(tostring(err):find("lib.nvim.pick.core: a step failed", 1, true), tostring(err))
    H.ok(tostring(err):find("kaputt", 1, true), tostring(err))
  end

  -- ── drain ────────────────────────────────────────────────────────────────────────────────────────────────
  do
    local env = setup({ budget_ms = 5 })
    local a, b = env.s:add(env.work(23)), env.s:add(env.work(4))
    H.eq(env.s:drain(), true)
    H.eq(a.done and b.done, true)
    H.eq(env.t, 27)
    H.eq(env.s:drain(), true, "nothing to do: done")
    -- a task that never ends: drain gives up
    env.s:add(function()
      env.t = env.t + 1
      return false
    end)
    H.eq(env.s:drain(50), false, "gives up when the time is over")
    H.eq(env.s:idle(), false)
  end

  -- ── defaults and the shared one ──────────────────────────────────────────────────────────────────────────
  do
    local s = scheduler.new()
    H.eq(s.budget_ms, 6)
    H.ok(rawequal(scheduler.shared(), scheduler.shared()), "one shared scheduler")
    H.ok(not rawequal(scheduler.shared(), s))
    -- the real clock and the real main loop
    local n = 0
    s:add(function()
      n = n + 1
      return n == 3
    end)
    H.ok(
      vim.wait(2000, function()
        return s:idle()
      end, 5),
      "runs on vim.schedule"
    )
    H.eq(n, 3)
    H.eq(s.stats.ticks, 3)
  end

  -- ── a step that lets the event loop run ──────────────────────────────────────────────────────────────────
  do
    -- a tick entered from a step of the tick that is running does nothing: no step runs inside itself, and no
    -- task is taken off the list in place of another
    local env = setup({ budget_ms = 10 })
    local a_calls, b_calls = 0, 0
    local drained
    env.s:add(function()
      a_calls = a_calls + 1
      if a_calls == 1 then
        env.s:tick()
        drained = env.s:drain(5)
      end
      return true
    end)
    env.s:add(function()
      b_calls = b_calls + 1
      return b_calls >= 2
    end)
    env.pump()
    H.eq(a_calls, 1, "the step was not entered a second time")
    H.eq(b_calls, 1, "the other task had its one slice")
    H.eq(drained, false, "drain from a step answers false instead of spinning")
    H.eq(env.s:idle(), false, "the unfinished task is still there")
    env.pump()
    H.eq(b_calls, 2)
    H.eq(env.s:idle(), true)

    -- a reporter that raises itself does not stop the tick
    local later = {}
    local s = scheduler.new({
      defer = function(fn)
        later[#later + 1] = fn
      end,
      on_error = function()
        error("the reporter is broken too")
      end,
    })
    local ran = false
    s:add(function()
      error("boom")
    end)
    s:add(function()
      ran = true
      return true
    end)
    later[1]()
    H.eq(ran, true, "the task after the failing one still ran")
    H.eq(s:idle(), true)
  end
end
