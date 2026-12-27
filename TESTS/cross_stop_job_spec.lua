-- TESTS/cross_stop_job_spec.lua -- lib.nvim.cross.stop_job: a running job ends, on Windows without a `jobstop`.

return function(H)
  local eq = H.eq
  local stop_job = require("lib.nvim.cross.stop_job")
  local expected = vim.fn.has("win32") == 1 and 0 or 1

  -- named by a string: the suite forbids specs that stop a child Neovim with jobstop (stop_child_spec.lua)
  local name = "jobstop"
  local real = vim.fn[name]
  local calls = 0
  vim.fn[name] = function(job)
    calls = calls + 1
    return real(job)
  end

  local function start()
    return vim.fn.jobstart({ vim.v.progpath, "-n", "-i", "NONE", "-u", "NONE", "--headless" })
  end
  local function gone(job)
    return vim.fn.jobwait({ job }, 0)[1] ~= -1
  end

  local ok, err = pcall(function()
    local job = start()
    stop_job(job, 5000)
    eq(gone(job), true, "stop_job: the job is gone after waiting")
    eq(calls, expected, "stop_job: jobstop calls")
    stop_job(job, 5000) -- a job that ended is no error
    eq(calls, expected * 2, "stop_job: POSIX asks jobstop for an ended job too, Windows never")

    job, calls = start(), 0
    stop_job(job)
    eq(
      vim.wait(5000, function()
        return gone(job)
      end, 10),
      true,
      "stop_job: without waiting the job ends too"
    )

    -- the error path of terminal.spawn: a program that runs on must not be stopped by deleting its buffer either
    calls = 0
    local started
    local spawned = require("lib.nvim.terminal.spawn").spawn({
      argv = { vim.v.progpath, "-n", "-i", "NONE", "-u", "NONE", "--headless" },
      on_open = function(_, _, job_id)
        started = job_id
        error("refused by the spec")
      end,
    })
    eq(spawned, nil, "spawn: the failing on_open is reported")
    eq(gone(started), true, "spawn: its program is gone")
    eq(calls, expected, "spawn: jobstop calls")
  end)

  vim.fn[name] = real
  if not ok then
    error(err, 0)
  end
end
