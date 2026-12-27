-- TESTS/system_job_chain_start_spec.lua — job.chain with a step that cannot be started.
-- `vim.system` is a fake: no process is started.

return function(H)
  local eq, ok = H.eq, H.ok

  local calls, results = {}, nil
  H.with_patched(vim, "system", function(cmd, _, on_exit)
    if ((cmd[1] or ""):match("[^/\\]*$")) == "missing" then
      error("ENOENT: no such file or directory")
    end
    on_exit({ code = 0, signal = 0, stdout = "", stderr = "" })
  end, function()
    local ran = pcall(
      require("lib.nvim.system.job").chain,
      { { command = "first" }, { command = "missing" }, { command = "never" } },
      function(done_ok, done_results)
        calls[#calls + 1] = done_ok
        results = done_results
      end
    )
    ok(ran, "chain: does not raise")
    vim.wait(200, function()
      return #calls > 0
    end, 10)
  end)

  eq(#calls, 1, "on_done: once")
  eq(calls[1], false, "as a failure")
  eq(#results, 2, "no step after the one that did not start")
  eq(results[2].code, -1, "its result says so")
  ok(results[2].stderr:find("ENOENT", 1, true), "with the reason: " .. results[2].stderr)
end
