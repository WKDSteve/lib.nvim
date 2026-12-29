---@module 'lib.nvim.cross.fs.lock'
--- Diagnose *who* is holding a file open on Windows — the counterpart to
--- `lib.nvim.cross.fs.mutate`, which can only tell you *that* a mutation
--- failed with `EBUSY`/`EPERM`/`EACCES`.
---
--- Those codes are libuv's rendering of `ERROR_SHARING_VIOLATION`: some
--- process has the file open without `FILE_SHARE_DELETE`. The code alone is a
--- dead end for a user, and the usual suspicion — "my editor has the file
--- open" — is wrong: Neovim closes a file after reading it and keeps only its
--- swap file open. So this module answers the question directly, via the
--- Windows Restart Manager (`rstrtmgr.dll`), the same API installers use to
--- ask "please close these applications first". It needs no administrator
--- rights.
---
--- The query is a PowerShell process, so it is asynchronous by nature and
--- every entry point that needs it takes a callback.

local M = {}

local uv, fn = vim.uv or vim.loop, vim.fn

---@internal
---@return boolean
local function is_windows()
  return fn.has("win32") == 1 or fn.has("win64") == 1
end

-- The folder of this file, made absolute while it is loaded: over a relative runtime path (`rtp+=.`) the
-- source is relative too and means another folder once Neovim has changed directory.
local HERE = (function()
  local source = debug.getinfo(1, "S").source
  local file = source:sub(1, 1) == "@" and uv.fs_realpath(source:sub(2))
  return file and vim.fs.dirname(file) or nil
end)()

-- The helper script ships next to this file (see `lock.ps1`).
---@return string|nil path
local function helper_script()
  local path = HERE and (HERE .. "/lock.ps1")
  return path and uv.fs_stat(path) and path or nil
end

---Whether holder lookup is available on this platform. `probe` works
---everywhere; only `who`/`report`'s holder list is Windows-only.
---@return boolean
function M.supported()
  return is_windows()
end

---Attempt the very operation that fails in the wild — a rename — and undo it
---when it unexpectedly succeeds.
---
---A live probe beats reasoning about an error the user saw minutes ago: these
---locks are transient, and the question that matters is whether the file is
---*still* locked while you are looking at it. Renaming (rather than opening)
---is deliberate: it is the operation that actually trips over a missing
---`FILE_SHARE_DELETE`, so a reader-only lock that would never break a rename
---does not produce a false alarm.
---
---The name it is parked under is one nobody has: `fs_rename` silently replaces what lies there, and that can be the
---very file an earlier probe could not put back.
---@param path string  Absolute path to test.
---@return boolean ok  True when the path could be renamed and restored.
---@return string|nil err  libuv error of the failed rename, or a restore failure.
function M.probe(path)
  local probe_path, n = path .. ".libnvim-lockprobe", 1
  while uv.fs_lstat(probe_path) do
    n = n + 1
    probe_path = ("%s.libnvim-lockprobe-%d"):format(path, n)
  end
  local ok, err = uv.fs_rename(path, probe_path)
  if not ok then
    return false, tostring(err)
  end

  local back_ok, back_err = uv.fs_rename(probe_path, path)
  if not back_ok then
    -- Leaving the file parked under the probe name would be a far worse
    -- outcome than the lock we came to diagnose, so this must not be silent.
    return false,
      ("probe renamed the file but could not restore it — it is now at %s (%s)"):format(
        probe_path,
        tostring(back_err)
      )
  end
  return true, nil
end

---List the processes holding `path` open.
---
---Asynchronous: the lookup spawns PowerShell, which takes a moment to compile
---the shim. An empty list means nothing holds the file right now — for a lock
---that has already passed, that is the expected answer. For a folder there is
---no answer (`nil` and the reason): Windows does not tell who holds one.
---
---The callback always comes: a lookup that does not finish within
---`opts.timeout` ms (default 60000, generous on purpose: a cold PowerShell on
---a loaded CI runner needs far longer than on a desktop) is killed and
---answered with `(nil, "holder lookup timed out ...")` instead of never.
---@param path string  Absolute path to query.
---@param cb fun(holders: Lib.Cross.Fs.Lock.Holder[]|nil, err: string|nil)
---@param opts? { timeout?: integer }
function M.who(path, cb, opts)
  if not is_windows() then
    cb(nil, "holder lookup is Windows-only (Restart Manager)")
    return
  end

  -- The Restart Manager answers "nobody" for every folder, also for one a process stands in.
  if (uv.fs_stat(path) or {}).type == "directory" then
    cb(nil, "Windows names the holders of files only, not those of a folder")
    return
  end

  local script = helper_script()
  if not script then
    cb(nil, "the helper script lock.ps1 of lib.nvim is missing")
    return
  end

  local executable = require("lib.nvim.cross.executable")
  local exe = executable.installed("pwsh") and "pwsh" or "powershell"
  local timeout = (opts and opts.timeout) or 60000
  local started, why = pcall(
    vim.system,
    executable.argv({ exe, "-NoProfile", "-NonInteractive", "-File", script, "-Path", path }),
    -- Its own working directory, not Neovim's: on Windows a process's cwd
    -- holds that folder, and the folder asked about is usually the one Neovim
    -- stands in (a move of it just failed). Inheriting it, the lookup itself
    -- held the folder for its whole run and made the user's retry fail too.
    { text = true, timeout = timeout, cwd = vim.env.SystemRoot or uv.os_tmpdir() },
    vim.schedule_wrap(function(res)
      if res.code == 124 then -- vim.system reports its own timeout kill as 124
        cb(nil, ("holder lookup timed out after %d ms"):format(timeout))
        return
      end
      local ps = require("lib.nvim.cross.powershell")
      if res.code ~= 0 and not ps.started(res.stdout) then
        local why = ps.is_policy_refusal(res.stderr)
            and "the execution policy of this machine does not allow it (it refuses unsigned scripts), " .. "and lib.nvim does not bypass it"
          or vim.trim(res.stderr or "")
        cb(nil, "PowerShell did not run the helper script: " .. why)
        return
      end
      if res.code ~= 0 then
        cb(nil, vim.trim(res.stderr or "") ~= "" and vim.trim(res.stderr) or "query failed")
        return
      end
      local out = vim.trim((res.stdout or ""):gsub(vim.pesc(ps.STARTED), ""))
      if out == "NO_HOLDER" then
        cb({}, nil)
        return
      end
      if out == "" then -- the script always says something; silence is not "nobody"
        cb(nil, "holder lookup gave no answer")
        return
      end
      ---@type Lib.Cross.Fs.Lock.Holder[]
      local holders = {}
      for _, line in ipairs(vim.split(out, "\n")) do
        local pid, name, app = vim.trim(line):match("^(%d+)\t([^\t]*)\t(.*)$")
        local pid_n = pid and tonumber(pid) or nil
        if pid_n then
          holders[#holders + 1] = { pid = pid_n, name = name, app = vim.trim(app) }
        end
      end
      cb(holders, nil)
    end)
  )
  if not started then
    cb(nil, "PowerShell could not be started: " .. require("lib.nvim.cross.executable.plain")(why))
  end
end

---Ready-made human-readable diagnosis: path facts, a live rename probe, and
---the holder list. Provided here so every consumer renders the same report
---instead of each inventing its own wording for the same three findings.
---@param path string  Absolute path to diagnose.
---@param cb fun(lines: string[])
function M.report(path, cb)
  local lines = {
    "path:   " .. path,
    -- not `filereadable`: a folder, and a file that may not be read, are there, too
    "exists: " .. (uv.fs_stat(path) and "yes" or "NO"),
  }

  local ok, err = M.probe(path)
  lines[#lines + 1] = ""
  lines[#lines + 1] = "rename probe:"
  lines[#lines + 1] = ok and "  renameable right now (no lock at this moment)"
    or ("  NOT renameable: " .. tostring(err))

  if not is_windows() then
    cb(lines)
    return
  end

  M.who(path, function(holders, werr)
    lines[#lines + 1] = ""
    lines[#lines + 1] = "handle holders (Windows Restart Manager):"
    if werr then
      lines[#lines + 1] = "  lookup failed: " .. werr
    elseif not holders or #holders == 0 then
      lines[#lines + 1] = "  none — no process holds this file open right now"
    else
      for _, h in ipairs(holders) do
        lines[#lines + 1] = ("  pid %d  %s  [%s]"):format(h.pid, h.name, h.app)
      end
    end
    cb(lines)
  end)
end

---@type Lib.Cross.Fs.Lock
return M
