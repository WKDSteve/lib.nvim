---@module 'lib.nvim.cross.uv.wait_until'
--- Poll a predicate on a libuv timer until it returns true or a maximum
--- number of attempts is reached. Generic — not tied to any specific
--- filesystem/process use case (e.g. "wait for a file to appear", "wait for
--- a port to open").

---@param predicate fun(): boolean
---@param opts? { interval_ms?: integer, max_attempts?: integer }
---@param cb fun(ok: boolean)
return function(predicate, opts, cb)
  opts = opts or {}
  local interval_ms = opts.interval_ms or 100
  local max_attempts = opts.max_attempts or 50

  local loop = vim.uv or vim.loop
  local timer = loop.new_timer()
  -- libuv returns nil instead of raising when it cannot allocate a handle.
  -- Report that the same way an exhausted poll does, rather than letting a
  -- caller's callback blow up on a nil timer.
  if not timer then
    vim.schedule(function()
      cb(false)
    end)
    return
  end
  local attempts = 0
  local reported = false

  local function stop(ok)
    pcall(timer.stop, timer)
    pcall(timer.close, timer)
    vim.schedule(function()
      cb(ok)
    end)
  end

  timer:start(0, interval_ms, function()
    attempts = attempts + 1
    -- a predicate that throws counts as "not yet": letting it through would skip the attempt limit
    local ran, ok = pcall(predicate)
    if not ran then
      if not reported then
        reported = true
        local err = tostring(ok)
        vim.schedule(function()
          vim.notify("[lib.nvim.cross.uv.wait_until] " .. err, vim.log.levels.ERROR)
        end)
      end
      ok = false
    end
    if ok then
      stop(true)
    elseif attempts >= max_attempts then
      stop(false)
    end
  end)
end
