-- TESTS/wait_until_throwing_spec.lua — wait_until with a predicate that throws.
-- The libuv timer is a fake that the spec fires itself.

return function(H)
  local eq, ok = H.eq, H.ok

  local timer = {
    start = function(self, _, _, cb)
      self.fire = cb
    end,
    stop = function() end,
    close = function(self)
      self.closed = true
    end,
  }
  local answers, messages = {}, {}

  H.with_patched(vim, "notify", function(msg)
    messages[#messages + 1] = msg
  end, function()
    H.with_patched(vim, "uv", {
      new_timer = function()
        return timer
      end,
    }, function()
      require("lib.nvim.cross.uv.wait_until")(function()
        error("boom")
      end, { max_attempts = 3 }, function(done)
        answers[#answers + 1] = done
      end)
    end)

    for _ = 1, 3 do
      if not timer.closed then
        pcall(timer.fire)
      end
    end
    vim.wait(50, function()
      return false
    end, 10)
  end)

  ok(timer.closed, "the timer is closed after the last attempt")
  eq(#answers, 1, "the callback is called once")
  eq(answers[1], false, "with false")
  eq(#messages, 1, "the error is reported once")
  ok(messages[1]:find("boom", 1, true), "with its message")
end
