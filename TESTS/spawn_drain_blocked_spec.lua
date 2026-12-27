-- TESTS/spawn_drain_blocked_spec.lua -- output that is still unread when the editor was blocked for
-- more than a second after the exit is not lost. libuv is a fake: no process is started. It keeps the
-- order of a real loop turn: a timer that came due runs before the next chunk is read.

return function(H)
  local eq, ok = H.eq, H.ok
  local real = vim.uv or vim.loop
  local unpack_args = table.unpack or unpack

  ---@param module string
  ---@param ... any arguments between argv and the end of the call
  local function start(module, ...)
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
        timer.start = function(self, ms, again, cb)
          self.again, self.cb = again, cb
          self.due = real.hrtime() + ms * 1e6
        end
        timer.stop = function(self)
          self.due = nil
        end
        run.timers[#run.timers + 1] = timer
        return timer
      end,
      spawn = function(_, _, on_exit)
        run.exit = on_exit
        return closable()
      end,
    }
    local args = { n = select("#", ...), ... }
    run.within = function(fn)
      H.with_patched(vim, "uv", fake, fn)
    end
    run.within(function()
      require(module)({ "fake" }, unpack_args(args, 1, args.n))
    end)

    --- The timer phase of one loop turn.
    run.timer_phase = function()
      for _, timer in ipairs(run.timers) do
        if timer.due and not timer.closed and real.hrtime() >= timer.due then
          timer.due = timer.again > 0 and real.hrtime() + timer.again * 1e6 or nil
          timer.cb()
        end
      end
    end
    --- One loop turn that reads `data` from stdout, if the pipe is still open.
    run.turn = function(data)
      run.within(function()
        run.timer_phase()
        if not run.pipes[1].closed then
          run.pipes[1].read(nil, data)
        end
      end)
    end
    return run
  end

  local function delivered()
    vim.wait(50, function()
      return false
    end, 10)
  end

  local expected = {}
  for i = 1, 200 do
    expected[i] = "line " .. i
  end

  -- spawn_stream: on_line blocks once for 1.5 s while most of the output is still in the pipe
  local lines, exits = {}, 0
  local a = start("lib.nvim.cross.uv.spawn_stream", {}, function(line)
    lines[#lines + 1] = line
    if #lines == 1 then
      real.sleep(1500)
    end
  end, function()
    exits = exits + 1
  end)
  a.within(function()
    a.exit(0, 0)
  end)
  for i = 1, #expected do
    a.turn(expected[i] .. "\n")
  end
  a.turn(nil)
  a.within(function()
    a.pipes[2].read(nil, nil)
  end)
  delivered()
  eq(#lines, #expected, "spawn_stream: every line arrived")
  eq(table.concat(lines, "|"), table.concat(expected, "|"), "spawn_stream: in order")
  eq(exits, 1, "spawn_stream: on_exit once")
  for _, timer in ipairs(a.timers) do
    ok(timer.closed, "spawn_stream: every timer is closed")
  end

  -- spawn_capture: the editor is blocked from outside between the exit and the next read
  local result, answers = nil, 0
  local b = start("lib.nvim.cross.uv.spawn_capture", {}, function(r)
    answers, result = answers + 1, r
  end)
  b.within(function()
    b.exit(0, 0)
  end)
  real.sleep(1500)
  for i = 1, #expected do
    b.turn(expected[i] .. "\n")
  end
  b.turn(nil)
  b.within(function()
    b.pipes[2].read(nil, nil)
  end)
  delivered()
  eq(answers, 1, "spawn_capture: on_done once")
  eq(result.stdout, table.concat(expected, "\n") .. "\n", "spawn_capture: nothing is missing")
  for _, timer in ipairs(b.timers) do
    ok(timer.closed, "spawn_capture: every timer is closed")
  end

  -- ten quiet ticks end the wait, and output in between starts the count again
  local c_answers = 0
  local c = start("lib.nvim.cross.uv.spawn_capture", {}, function()
    c_answers = c_answers + 1
  end)
  c.within(function()
    c.exit(0, 0)
  end)
  local function ticks(run, n)
    run.within(function()
      for _ = 1, n do
        if not run.timers[1].closed then
          run.timers[1].cb()
        end
      end
    end)
  end
  ticks(c, 9)
  c.within(function()
    c.pipes[1].read(nil, "x")
  end)
  ticks(c, 9)
  delivered()
  eq(c_answers, 0, "nine quiet ticks are not the end")
  ticks(c, 1)
  delivered()
  eq(c_answers, 1, "the tenth quiet tick is")
  ok(c.timers[1].closed, "the drain timer is closed")

  -- spawn_capture stops after 50 ticks even while output keeps coming, spawn_stream does not
  local d_answers = 0
  local d = start("lib.nvim.cross.uv.spawn_capture", {}, function()
    d_answers = d_answers + 1
  end)
  d.within(function()
    d.exit(0, 0)
  end)
  local e_exits = 0
  local e = start("lib.nvim.cross.uv.spawn_stream", {}, function() end, function()
    e_exits = e_exits + 1
  end)
  e.within(function()
    e.exit(0, 0)
  end)
  for _, run in ipairs({ d, e }) do
    for _ = 1, 60 do
      if not run.pipes[1].closed then
        run.within(function()
          run.pipes[1].read(nil, "x\n")
        end)
        ticks(run, 1)
      end
    end
  end
  delivered()
  eq(d_answers, 1, "spawn_capture: the cap ends it")
  eq(e_exits, 0, "spawn_stream: no cap while data comes")
  ticks(e, 10)
  delivered()
  eq(e_exits, 1, "spawn_stream: quiet ends it")
end
