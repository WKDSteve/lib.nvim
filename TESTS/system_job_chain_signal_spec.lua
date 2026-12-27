-- TESTS/system_job_chain_signal_spec.lua — job.chain stops at a step a signal ended.
-- `vim.system` is a fake: no process is started.

return function(H)
  local eq = H.eq

  local started, answer = {}, nil
  H.with_patched(vim, "system", function(cmd, _, on_exit)
    local name = ((cmd[1] or ""):match("[^/\\]*$"))
    started[#started + 1] = name
    on_exit({ code = 0, signal = name == "killed" and 9 or 0, stdout = "", stderr = "" })
  end, function()
    require("lib.nvim.system.job").chain(
      { { command = "killed" }, { command = "never" } },
      function(done_ok)
        answer = done_ok
      end
    )
  end)

  eq(answer, false, "a killed step is a failure")
  eq(table.concat(started, ","), "killed", "and nothing is started after it")
end
