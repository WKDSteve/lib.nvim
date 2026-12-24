-- TESTS/deps_project_waiters_spec.lua -- callers that share one project walk are each answered, also when
-- one of them cancels itself or raises from inside its own callback.

return function(H)
  local eq = H.eq
  local project = require("lib.nvim.deps.project")
  local walk = require("lib.nvim.deps.project.walk")

  local function run(first)
    local finish
    local got = {}
    H.with_patched(walk, "run", function(_, _, on_done)
      finish = on_done
      return function() end
    end, function()
      project.forget()
      local cancel
      cancel = project.scan("/zz/waiters", nil, function()
        got[#got + 1] = "first"
        first(cancel)
      end)
      project.scan("/zz/waiters", nil, function()
        got[#got + 1] = "second"
      end)
      pcall(finish, { keys = {}, total = 0, root_unreadable = false })
    end)
    project.forget()
    return table.concat(got, ",")
  end

  eq(
    run(function(cancel)
      cancel()
    end),
    "first,second",
    "a waiter that cancels itself does not skip the next one"
  )

  local reported = {}
  local real_schedule = vim.schedule
  local result
  H.with_patched(vim, "schedule", function(fn)
    reported[#reported + 1] = fn
  end, function()
    result = run(function()
      error("boom from the first waiter")
    end)
  end)
  eq(result, "first,second", "a raising waiter does not starve the next one")
  eq(#reported, 1, "the error is still reported, on a later loop turn")
  local ok_late, err = pcall(reported[1])
  eq(ok_late, false, "the deferred report raises")
  H.ok(tostring(err):find("boom from the first waiter", 1, true), "with the original message")
  eq(vim.schedule, real_schedule, "schedule is restored")
end
