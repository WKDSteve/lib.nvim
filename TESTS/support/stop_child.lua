-- TESTS/support/stop_child.lua -- end a child Neovim that a spec started with `jobstart(..., { rpc = true })`: it is
-- told to quit and waited for, `jobstop` only if it does not.
--
-- `jobstop` on Windows ends, with exit code 15, every process whose parent pid is the child's, without looking at
-- when it started. A child that got the pid of a dead ancestor of this suite takes the suite with it (seen on the
-- hosted runner: the run ended in the middle of a spec, exit code 15, no FAIL line).

---@param chan integer The job of the child.
---@return integer code Its exit code; -1 when it did not quit in time and was stopped.
return function(chan)
  -- out of a prompt or a pending command first: the quit would wait behind it
  pcall(vim.rpcnotify, chan, "nvim_input", "<C-\\><C-N>")
  pcall(vim.rpcnotify, chan, "nvim_command", "qa!")
  local code = vim.fn.jobwait({ chan }, 5000)[1]
  if code == -1 then
    io.stdout:write("stop_child: the child did not quit, it is stopped\n")
    require("lib.nvim.cross.stop_job")(chan)
  end
  return code
end
