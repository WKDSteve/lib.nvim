-- TESTS/spawn_stream_drain_spec.lua -- spawn_stream answers after the child exited, also while a pipe
-- stays open (a program the child left running holds it). libuv is a fake: no process is started.

return function(H)
  local eq, ok = H.eq, H.ok

  ---@param timeout_ms integer|nil
  local function start(timeout_ms)
    local run = { pipes = {}, timers = {}, lines = {} }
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
      require("lib.nvim.cross.uv.spawn_stream")({ "fake" }, { timeout_ms = timeout_ms }, function(l)
        run.lines[#run.lines + 1] = l
      end, function(result)
        run.calls = (run.calls or 0) + 1
        run.result = result
      end)
    end)
    run.out, run.err = run.pipes[1].read, run.pipes[2].read
    return run
  end

  local function delivered()
    vim.wait(50, function()
      return false
    end, 10)
  end

  -- no timeout asked for, a pipe that never ends
  local a = start(nil)
  a.out(nil, "one\ntw")
  a.exit(3, 0)
  a.out(nil, "o\ntail")
  delivered()
  eq(a.calls, nil, "waits for the end of the output")
  ok(a.timers[1] ~= nil, "a drain timer runs")
  for _ = 1, 10 do
    a.timers[1].fire()
  end
  delivered()
  eq(a.calls, 1, "answers without the end of the output")
  eq(a.result.code, 3, "with the exit code of the child")
  eq(table.concat(a.lines, ","), "one,two,tail", "every line, the unterminated one too")
  ok(a.timers[1].closed, "the drain timer is closed")

  -- the timeout falls into that wait: the child exited in time
  local b = start(5000)
  b.exit(0, 0)
  b.timers[1].fire()
  delivered()
  eq(b.calls, 1, "the timeout ends the wait")
  eq(b.result.timed_out, false, "a child that exited did not time out")
  ok(b.result.ok, "and is ok")
  ok(not b.killed, "nothing is killed")
  for _, timer in ipairs(b.timers) do
    ok(timer.closed, "every timer is closed")
  end

  -- both pipes end: the answer comes at once, without a drain timer
  local c = start(nil)
  c.out(nil, nil)
  c.err(nil, nil)
  c.exit(0, 0)
  delivered()
  eq(c.calls, 1, "answers at once")
  eq(#c.timers, 0, "no timer for a run that is already over")
end
