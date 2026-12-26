---@module 'lib.nvim.cross.stop_job'
--- Stop a running job without ending processes that have nothing to do with it.
---
--- On Windows Neovim's `jobstop` ends every process whose parent pid equals the job's, without comparing start
--- times, so it also takes a stranger along whose dead parent had that pid before. There only the job's own process is
--- killed. What runs on the console of a terminal job ends with that console; a program the job detached stays.

---@param job integer A job id (`jobstart`, a terminal's channel).
---@param wait_ms? integer Block until the job is gone, at most this long: for a caller that goes on to delete the job's
---  buffer or to leave Neovim, both of which would otherwise stop the still open job themselves.
return function(job, wait_ms)
  if require("lib.nvim.cross.platform.is_windows")() then
    -- A job that already ended has no pid to ask for: nothing to stop then.
    local ok, pid = pcall(vim.fn.jobpid, job)
    if not (ok and pid and pid > 0) then
      return
    end
    (vim.uv or vim.loop).kill(pid, "sigkill")
  else
    pcall(vim.fn.jobstop, job)
  end
  if wait_ms then
    pcall(vim.fn.jobwait, { job }, wait_ms)
  end
end
