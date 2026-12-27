-- TESTS/spawn_capture_drain_spec.lua — spawn_capture reads the output to its end.
-- libuv is a fake: no process is started, the order of exit and pipe events is stated here.

return function(H)
  local eq, ok = H.eq, H.ok

  ---@param timeout_ms integer|nil
  local function start(timeout_ms)
    local run = { pipes = {}, timers = {} }
    local function closable()
      return {
        close = function(self)
          self.closed = true
        end,
      }
    end
    local fake = {
      new_pipe = function()
        local pipe = closable()
        pipe.read_start = function(self, cb)
          self.read = cb
        end
        run.pipes[#run.pipes + 1] = pipe
        return pipe
      end,
      new_timer = function()
        local timer = closable()
        timer.start = function(self, ms, _, cb)
          self.ms, self.fire = ms, cb
        end
        timer.stop = function() end
        run.timers[#run.timers + 1] = timer
        return timer
      end,
      spawn = function(_, _, on_exit)
        run.exit = on_exit
        local handle = closable()
        handle.kill = function()
          run.killed = true
        end
        return handle
      end,
    }
    H.with_patched(vim, "uv", fake, function()
      require("lib.nvim.cross.uv.spawn_capture")(
        { "fake" },
        { timeout_ms = timeout_ms },
        function(r)
          run.calls = (run.calls or 0) + 1
          run.result = r
        end
      )
      run.out, run.err = run.pipes[1].read, run.pipes[2].read
      -- `uv()` is asked again for the timer made at exit, so the fake stays while the events run
      run.events = function(fn)
        H.with_patched(vim, "uv", fake, fn)
      end
    end)
    return run
  end

  local function delivered()
    vim.wait(50, function()
      return false
    end, 10)
  end

  -- the exit is reported before the rest of the output was read
  local a = start(nil)
  a.events(function()
    a.out(nil, "one ")
    a.exit(0, 0)
    a.out(nil, "two")
    a.err(nil, "warn")
    a.out(nil, nil)
    a.err(nil, nil)
  end)
  delivered()
  eq(a.calls, 1, "on_done: once")
  eq(a.result.stdout, "one two", "stdout: what arrived after the exit is in it")
  eq(a.result.stderr, "warn", "stderr: too")
  ok(a.result.ok, "a clean exit is ok")

  -- a pipe that never ends does not hold the answer back, and a timeout in that time is none
  local b = start(5000)
  b.events(function()
    b.out(nil, "x")
    b.exit(0, 0)
  end)
  delivered()
  eq(b.calls, nil, "waits for the end of the output")
  b.events(function()
    b.timers[1].fire()
  end)
  delivered()
  eq(b.calls, 1, "answers without the end of the output")
  eq(b.result.timed_out, false, "a child that exited did not time out")
  eq(b.result.stdout, "x", "with what was read")
  ok(not b.killed, "nothing is killed")
  for _, timer in ipairs(b.timers) do
    ok(timer.closed, "every timer is closed")
  end

  local c = start(nil)
  c.events(function()
    c.exit(0, 0)
  end)
  c.events(function()
    ok(c.timers[1] ~= nil, "a drain timer runs")
    for _ = 1, 10 do
      c.timers[1].fire()
    end
  end)
  delivered()
  eq(c.calls, 1, "the drain timer answers")
end
