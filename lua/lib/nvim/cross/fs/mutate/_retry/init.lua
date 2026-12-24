---@module 'lib.nvim.cross.fs.mutate._retry'
--- `retry` and `defaults` of `lib.nvim.cross.fs.mutate`, on their own: `mutate.copy_file` is built on `fs.write`, and
--- `fs.write` needs the retry.

local retry_backoff = require("lib.nvim.patterns.retry_backoff")

local M = {}

---@internal
---Local, matching the precedent in `lib.nvim.buf_win_tab.windows_utils`.
---@return boolean
local function is_windows()
  return vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
end

---libuv surfaces errors as `"EPERM: operation not permitted"`, so match on the
---code prefix rather than the whole string.
---@type table<string, true>
local TRANSIENT = {
  EPERM = true, -- Windows: handle open elsewhere (watcher, indexer, AV)
  EACCES = true, -- Windows: same cause, different libuv mapping
  EBUSY = true, -- Windows: file mapped/in use; POSIX: mountpoint busy
}

---@internal
---@param err string|nil
---@return boolean
local function is_transient(err)
  if type(err) ~= "string" then
    return false
  end
  local code = err:match("^(%u+):") or err
  return TRANSIENT[code] == true
end

---@type Lib.Cross.Fs.Mutate.RetryOpts
M.defaults = {
  -- Retrying only pays off where the errors are spurious. See module header.
  attempts = is_windows() and 3 or 1,
  backoff_ms = 50,
  on_retry = nil,
}

---Run `op` until it succeeds or its error stops looking transient.
---
---Waits with `vim.wait` rather than `uv.sleep`: the delay is only useful if the
---event loop keeps running during it, since that is what lets pending libuv
---handle-close callbacks actually complete and release the very handle that
---caused the failure. `uv.sleep` would block the loop and guarantee the retry
---hits the identical state. A coroutine hands in `opts.wait`, which suspends it.
---
---@param op fun(): boolean|nil, string|nil  Returns libuv-style ok, err.
---@param opts? Lib.Cross.Fs.Mutate.RetryOpts
---@return boolean ok
---@return string|nil err  Error of the final attempt.
function M.run(op, opts)
  local cfg = vim.tbl_extend("force", M.defaults, opts or {})
  local attempts = math.max(1, cfg.attempts or 1)
  local backoff_ms = cfg.backoff_ms or 50

  local ok, err
  for attempt = 1, attempts do
    ok, err = op()
    if ok then
      return true, nil
    end
    if not is_transient(err) then
      return false, err
    end
    if attempt < attempts then
      -- Give a consumer the chance to release its own handles on the path
      -- before we try again — a retry alone does not help if *we* are the
      -- process holding it open.
      if cfg.on_retry then
        pcall(cfg.on_retry, attempt, err)
      end
      -- Escalating backoff: 50ms, 100ms, 200ms, … An AV scan or an indexer
      -- pass takes longer than a watcher close, so a flat delay would either
      -- be wastefully long for the common case or too short for the rare one.
      (cfg.wait or vim.wait)(
        retry_backoff.delay(attempt, { base_ms = backoff_ms, factor = 2, max_ms = math.huge })
      )
    end
  end
  return false, err
end

return M
