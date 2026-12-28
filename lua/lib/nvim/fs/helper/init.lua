---@module 'lib.nvim.fs.helper'
---@brief The file helper process: one child of this Neovim that lists, sizes and watches folders, for every plugin.
---@description
--- `filetree-helper` is a small read-only program (Rust, built and released by filetree.nvim) that lists
--- the files below a folder with the ignore rules of ripgrep, adds up the size of a folder and watches a
--- folder tree, also on Linux. This module finds it, starts it on first need, talks to it over
--- msgpack-RPC on stdin/stdout and hands its answers to whoever asked. One process serves every plugin.
--- Most callers want `lib.nvim.fs.fast`, which falls back to `fd`, `rg` and Lua when there is no helper.
---
--- Key responsibilities:
--- - `find()` / `available()`: is there a helper to use, and if not, why (for `:checkhealth`)
--- - `request(method, arg, handler, opts?)`: a generation per request; an answer of a dropped request is
---   thrown away before anybody sees it; `drop(gen, method?)` forgets one (and tells the helper);
---   `tell(gen, method, arg)` says something more about one that is open (`"follow"` for a watch)
--- - Before a program is started it is asked `--version`, asynchronously (the editor loop is never held):
---   the request that triggers the check is not taken (nil, the caller uses the next tier) and the helper
---   starts when the answer is good. A helper of a protocol `speaks()` does not take counts as one that could not start; one
---   that does not answer within `PING_TIMEOUT_MS` is ended, and the next check waits
---   `PING_RETRY_TIMEOUT_MS` before a second miss counts as an end
--- - A helper that ends or cannot start is not started again in this session: every request still
---   open gets `"lost"`, the callers go on without it, and the user is told once
--- - `state()`: everything at once, plain data
---
--- The mode decides, first match wins: `configure(mode)`, the provider a plugin set with
--- `set_mode_provider(fn)` (filetree.nvim hands over its option `native.fs.helper`),
--- `vim.g.lib_fs_helper`, else `"auto"`. `"auto"` uses `default_path()` (below `stdpath("data")`, where
--- filetree's `build()` puts it) when it is there; `false` never uses one; a path uses exactly that
--- program. On a machine with `NVIM_MACHINE_ROLE=workstation` no program is used, by `"auto"` or by a
--- path (`blocked()`: nothing native runs there until the EDR check clears it). A refused path is told
--- once and `:checkhealth` warns about it.
---
--- The helper answers by having this Neovim run `require('lib.nvim.fs.helper').on(kind, gen, payload)`
--- (it is started with `FILETREE_HELPER_SINK=lib.nvim.fs.helper`); that is the only thing it can make
--- the editor do.

require("lib.nvim.fs.helper.@types")

local machine_role = require("lib.nvim.cross.machine_role")
-- a bare program name is never started from the current folder
local executable = require("lib.nvim.cross.executable")

local uv = vim.uv or vim.loop

local M = {}

--- The protocol this module speaks (`filetree-helper --version` names its own); 3 has walk options.
M.PROTOCOL = 3

--- The newest protocol a program may speak and still be used: 4 is 3 and an index with fuzzy matching
--- (`index_open`, `match`), everything of 3 is unchanged in it.
M.NEWEST_PROTOCOL = 4

---Can this module work with a program of that protocol?
---@param protocol integer|nil
---@return boolean
function M.speaks(protocol)
  return type(protocol) == "number" and protocol >= M.PROTOCOL and protocol <= M.NEWEST_PROTOCOL
end

--- The module the helper calls back (`FILETREE_HELPER_SINK`).
M.SINK = "lib.nvim.fs.helper"

--- How long the `--version` check before the start may take before the start counts as failed (the process is then
--- ended and the request goes to the next tier).
M.PING_TIMEOUT_MS = 3000

--- A first start that missed `PING_TIMEOUT_MS` is no loss yet (a fresh build scanned by the virus
--- checker, a loaded machine): the next start waits this long, and only a second miss loses it.
M.PING_RETRY_TIMEOUT_MS = 10000

--- After a missed first check the second try waits this long: requests in between go straight to
--- the next tier, so a tree that lists and watches at once is not frozen for both limits in a row.
M.PING_RETRY_PAUSE_MS = 30000

---The command that runs the program `exe` (one argument more for `--version`). A seam for specs,
---which run a Lua stand-in through Neovim; plugins leave it alone.
---@param exe string
---@return string[]
function M._command(exe)
  return { exe }
end

local state = {
  ---@type integer|nil
  chan = nil,
  ---@type integer|nil
  pid = nil,
  ---@type string|nil  why the helper is out for the rest of the session
  lost = nil,
  told = false,
  stopping = false,
  generation = 0,
  ---@type table<integer, fun(kind: string, payload: any): boolean|nil>
  handlers = {},
  ---@type Lib.Fs.Helper.Mode|nil  set by `configure`; nil: from the provider, the global, "auto"
  override = nil,
  ---@type (fun(): Lib.Fs.Helper.Mode|nil)|nil
  provider = nil,
  ---@type { key: string, exe: string|nil, why: string|nil, refused: boolean|nil }|nil
  found = nil,
  ---@type boolean  the user was told that a path is refused
  refused_told = false,
  ---@type { version: string|nil, protocol: integer|nil }|nil  what the program said to `--version`
  info = nil,
  ---@type boolean  a version check already missed its time limit once
  slow = false,
  ---@type string|nil  the program whose `--version` was good (protocol matches)
  verified = nil,
  ---@type { version: string|nil, protocol: integer|nil }|nil
  verified_info = nil,
  ---@type boolean  a `--version` check is running
  checking = false,
  ---@type integer  which check is the current one (`configure` makes a running one stale)
  check_gen = 0,
  ---@type number  `uv.hrtime()` of that miss
  slow_at = 0,
}

---@return string
function M.binary_name()
  return uv.os_uname().sysname == "Windows_NT" and "filetree-helper.exe" or "filetree-helper"
end

---The folder `"auto"` looks in, `stdpath("data") .. "/filetree-helper"`.
---@return string
function M.install_dir()
  return ((vim.fn.stdpath("data") .. "/filetree-helper"):gsub("\\", "/"))
end

---Where `"auto"` looks for the program.
---@return string
function M.default_path()
  return M.install_dir() .. "/" .. M.binary_name()
end

---Is this the workstation, where nothing native may run until the EDR check clears it? Read as
---`lib.nvim.cross.machine_role` reads it.
---@return boolean
function M.workstation()
  return machine_role.is_workstation()
end

---Why no program may run on this machine, whatever names it; nil when one may. The one place of the
---workstation rule: `find()` (and so every start) and `version_of()` ask here.
---@return string|nil why
function M.blocked()
  if M.workstation() then
    return "off on the workstation (NVIM_MACHINE_ROLE=workstation): nothing native runs there before the EDR check"
  end
  return nil
end

---A path somebody set is not used here: say so, once (scheduled, `find()` may be asked anywhere).
---@param why string
local function tell_refused(why)
  if state.refused_told then
    return
  end
  state.refused_told = true
  vim.schedule(function()
    vim.notify(("[lib.nvim] %s; listings use fd and Lua"):format(why), vim.log.levels.WARN)
  end)
end

---Let a plugin hand over its own option (nil from it: the next source decides).
---@param fn (fun(): Lib.Fs.Helper.Mode|nil)|nil
function M.set_mode_provider(fn)
  state.provider = fn
  state.found = nil
end

---@return Lib.Fs.Helper.Mode
function M.mode()
  if state.override ~= nil then
    return state.override
  end
  if state.provider then
    local ok, value = pcall(state.provider)
    if ok and value ~= nil then
      return value
    end
  end
  if vim.g.lib_fs_helper ~= nil then
    return vim.g.lib_fs_helper
  end
  return "auto"
end

---Which program would be used, without starting it.
---@return string|nil exe
---@return string|nil why  Why none, when none.
function M.find()
  local mode = M.mode()
  local key = tostring(mode) .. "|" .. machine_role.get()
  if state.found and state.found.key == key then
    return state.found.exe, state.found.why
  end
  local exe, why, refused
  local named = type(mode) == "string" and mode ~= "" and mode ~= "auto"
  local blocked = M.blocked()
  if mode == false then
    why = "off (mode false)"
  elseif mode ~= "auto" and not named then
    why = 'the helper mode must be "auto", false or the path of the program'
  elseif blocked then
    why = blocked
    if named then
      refused = true
      why = ("the helper path is refused (%s): %s"):format(mode, blocked)
      tell_refused(why)
    end
  elseif mode == "auto" then
    if uv.fs_stat(M.default_path()) then
      exe = M.default_path()
    else
      why = "not installed (no "
        .. M.default_path()
        .. '; require("filetree.native.fs.helper").build() puts it there)'
    end
  elseif uv.fs_stat(mode) then
    exe = mode
  else
    why = "the helper path names no program: " .. mode
  end
  state.found = { key = key, exe = exe, why = why, refused = refused }
  return exe, why
end

---Can the helper be used now? False after it ended in this session.
---@return boolean ok
---@return string|nil why  Why not.
function M.available()
  if state.lost then
    return false, state.lost
  end
  local exe, why = M.find()
  return exe ~= nil, why
end

---@param reason string
local function lose(reason)
  state.lost = reason
  state.chan, state.pid, state.info = nil, nil, nil
  local waiting = state.handlers
  state.handlers = {}
  for _, handler in pairs(waiting) do
    pcall(handler, "lost", reason)
  end
  if not state.told then
    state.told = true
    vim.schedule(function()
      vim.notify(
        ("[lib.nvim] the file helper %s; listings fall back to fd and Lua for the rest of this session"):format(
          reason
        ),
        vim.log.levels.WARN
      )
    end)
  end
end

---@param exe string
---@param limit_ms integer
---@param on_result fun(info: { version: string|nil, protocol: integer|nil }|nil, err: string|nil, timed_out: boolean|nil)
---@return boolean started
local function check_async(exe, limit_ms, on_result)
  local cmd = M._command(exe)
  cmd[#cmd + 1] = "--version"
  -- vim.system's own deadline ends the program (SIGKILL) and reports exit code 124
  local ok = pcall(
    vim.system,
    executable.argv(cmd),
    { text = true, timeout = limit_ms },
    function(res)
      vim.schedule(function()
        if res.code == 124 then
          on_result(nil, ("no answer within %d ms"):format(limit_ms), true)
          return
        end
        local version, protocol
        if res.code == 0 and type(res.stdout) == "string" then
          version, protocol = res.stdout:match("filetree%-helper%s+(%S+)%s+%(protocol%s+(%d+)%)")
        end
        if not protocol then
          on_result(
            nil,
            ("exit code %s, no version in: %s"):format(
              tostring(res.code),
              vim.trim(res.stdout or "")
            )
          )
          return
        end
        on_result({ version = version, protocol = tonumber(protocol) })
      end)
    end
  )
  return ok
end

---How long leaving Neovim waits for the helper to be gone (ms).
local EXIT_WAIT_MS = 500

local exit_hooked = false

---@internal
---Stop the helper before Neovim leaves: it ends every job still open then with `jobstop`'s reach (on Windows also
---unrelated processes, lib.nvim.cross.stop_job). Open requests are dropped, nobody is served in a leaving editor.
local function hook_exit()
  if exit_hooked then
    return
  end
  exit_hooked = true
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("lib.nvim.fs.helper", { clear = true }),
    desc = "[lib.nvim] stop the file helper",
    callback = function()
      state.handlers = {}
      M.stop(EXIT_WAIT_MS)
    end,
  })
end

---Start the helper if it is not running. The first call for a program only checks `--version`
---(asynchronously, and answers nil: that request goes to the next tier); the helper starts when the
---check is good.
---@return integer|nil channel
local function start()
  if state.chan then
    return state.chan
  end
  if not M.available() then
    return nil
  end
  local exe = assert(M.find())
  if state.verified ~= exe then
    -- The program has not said what it is yet. Ask `--version` without blocking the editor; this
    -- request goes to the next tier, and the helper is started as soon as the answer is good.
    if state.checking then
      return nil
    end
    if state.slow and (uv.hrtime() - state.slow_at) / 1e6 < M.PING_RETRY_PAUSE_MS then
      -- the first check just missed its limit: no second wait this soon
      return nil
    end
    state.checking = true
    state.check_gen = state.check_gen + 1
    local gen = state.check_gen
    local started = check_async(
      exe,
      state.slow and M.PING_RETRY_TIMEOUT_MS or M.PING_TIMEOUT_MS,
      function(info, err, timed_out)
        if state.check_gen ~= gen then
          return -- `configure` ran meanwhile
        end
        state.checking = false
        if state.lost or M.find() ~= exe then
          return -- configured differently meanwhile
        end
        if not info then
          if timed_out and not state.slow then
            -- slow, not broken (yet): a later start waits longer
            state.slow, state.slow_at = true, uv.hrtime()
            return
          end
          lose(("did not answer --version (%s): %s"):format(exe, err))
          return
        end
        state.slow = false
        if not M.speaks(info.protocol) then
          lose(
            ("speaks protocol %s (version %s, %s), this lib.nvim needs %d; "):format(
              tostring(info.protocol),
              tostring(info.version),
              exe,
              M.PROTOCOL
            )
              .. 'require("filetree.native.fs.helper").build() puts a matching one there'
          )
          return
        end
        state.verified, state.verified_info = exe, info
        start() -- warm up: the next request finds it running
      end
    )
    if not started then
      state.checking = false
      lose(("could not be started (%s)"):format(exe))
    end
    return nil
  end
  local chan
  local ok, result = pcall(vim.fn.jobstart, executable.argv(M._command(exe)), {
    rpc = true,
    env = { FILETREE_HELPER_SINK = M.SINK },
    on_exit = function(_, code)
      if state.chan ~= chan then
        return
      end
      -- stopped on purpose, or Neovim is quitting and took it along: no end to report
      if state.stopping or vim.v.exiting ~= vim.NIL then
        state.chan, state.pid, state.info = nil, nil, nil
        return
      end
      lose(("ended (exit code %s)"):format(tostring(code)))
    end,
  })
  if not ok or type(result) ~= "number" or result <= 0 then
    lose(
      ("could not be started (%s): %s"):format(
        exe,
        require("lib.nvim.cross.executable.plain")(result)
      )
    )
    return nil
  end
  chan = result
  local pid_ok, pid = pcall(vim.fn.jobpid, chan)
  state.info = state.verified_info
  state.chan = chan
  state.stopping = false
  state.pid = pid_ok and pid or nil
  hook_exit()
  return chan
end

---Ask the helper for something. `handler(kind, payload)` gets every answer of this request, on the main
---loop; it returns true to hear more (a listing comes in batches), anything else ends the request. A
---helper that ends meanwhile calls it once more with `"lost"` and the reason.
---@param method "walk"|"size"|"watch"
---@param arg string  The folder.
---@param handler fun(kind: string, payload: any): boolean|nil
---@param opts? Lib.Fs.Helper.WalkOpts  For `"walk"`: nil lists as protocol 2 did; a wrong option is answered with `"error"`.
---@return integer|nil generation  Nil when there is no helper (the handler is not called then).
function M.request(method, arg, handler, opts)
  local chan = start()
  if not chan then
    return nil
  end
  state.generation = state.generation + 1
  local gen = state.generation
  state.handlers[gen] = handler
  local ok, err
  if opts ~= nil then
    ok, err = pcall(vim.rpcnotify, chan, method, gen, arg, opts)
  else
    ok, err = pcall(vim.rpcnotify, chan, method, gen, arg)
  end
  if not ok then
    state.handlers[gen] = nil
    lose("could not be reached: " .. tostring(err))
    return nil
  end
  return gen
end

---Forget a request: nothing more of it reaches anybody. With `method` the helper is told too
---(`"cancel"` for a listing, `"unwatch"` for a watch).
---@param gen integer
---@param method? "cancel"|"unwatch"
function M.drop(gen, method)
  state.handlers[gen] = nil
  if method and state.chan then
    pcall(vim.rpcnotify, state.chan, method, gen)
  end
end

---Say something more about a request that is still open: `"follow"` makes the watch `gen` watch the
---folder `arg` too, whatever the ignore rules say about it. Nothing when the request is over.
---@param gen integer
---@param method "follow"
---@param arg string
function M.tell(gen, method, arg)
  if state.handlers[gen] and state.chan then
    pcall(vim.rpcnotify, state.chan, method, gen, arg)
  end
end

---An answer of the helper. Called by the helper itself (through `nvim_exec_lua`), never by a plugin.
---@param kind string
---@param gen integer
---@param payload any
function M.on(kind, gen, payload)
  local handler = state.handlers[gen]
  -- an answer of a request somebody dropped, or of an older helper
  if not handler then
    return
  end
  local ok, more = pcall(handler, kind, payload)
  if not ok then
    state.handlers[gen] = nil
    vim.schedule(function()
      vim.notify("[lib.nvim] a file helper answer failed: " .. tostring(more), vim.log.levels.WARN)
    end)
  elseif not more then
    state.handlers[gen] = nil
  end
end

---Stop the helper (not counted as its end: it is started again on the next request). Every request
---still open gets `"lost"`.
---@param wait_ms? integer Block until the process is gone, at most this long.
function M.stop(wait_ms)
  local chan = state.chan
  if not chan then
    return
  end
  state.stopping = true
  local waiting = state.handlers
  state.handlers = {}
  for _, handler in pairs(waiting) do
    pcall(handler, "lost", "stopped")
  end
  require("lib.nvim.cross.stop_job")(chan, wait_ms)
  state.chan, state.pid, state.info = nil, nil, nil
end

---Use `mode` instead of the provider and the global (nil: back to them), and forget an earlier end.
---For specs, and for a user who installed the program during the session.
---@param mode? Lib.Fs.Helper.Mode
function M.configure(mode)
  M.stop()
  state.override = mode
  state.found = nil
  state.lost = nil
  state.told = false
  state.refused_told = false
  state.slow = false
  state.verified, state.verified_info, state.checking = nil, nil, false
  state.check_gen = state.check_gen + 1
end

---@return Lib.Fs.Helper.State
function M.state()
  local exe, why = M.find()
  return {
    mode = M.mode(),
    exe = exe,
    running = state.chan ~= nil,
    checking = state.checking,
    pid = state.pid,
    off = why,
    refused = state.found and state.found.refused or false,
    lost = state.lost,
    requests = vim.tbl_count(state.handlers),
    version = state.info and state.info.version,
    protocol = state.info and state.info.protocol,
  }
end

---What a program says about itself to `--version` (`filetree-helper 0.2.0 (protocol 3)`), without
---starting it as the helper. Blocks for at most `M.PING_TIMEOUT_MS`; for `:checkhealth`. Runs nothing
---where `blocked()` says no program may run.
---@param exe string
---@return string|nil version
---@return integer|nil protocol
function M.version_of(exe)
  if M.blocked() then
    return nil, nil
  end
  local cmd = M._command(exe)
  cmd[#cmd + 1] = "--version"
  local ok, proc = pcall(vim.system, executable.argv(cmd), { text = true })
  if not ok then
    return nil, nil
  end
  local res = proc:wait(M.PING_TIMEOUT_MS)
  if res.code ~= 0 or type(res.stdout) ~= "string" then
    return nil, nil
  end
  local version, protocol = res.stdout:match("filetree%-helper%s+(%S+)%s+%(protocol%s+(%d+)%)")
  return version, tonumber(protocol)
end

---`:checkhealth`: what the helper does on this machine.
---@param ok fun(msg: string)
---@param info fun(msg: string)
---@param warn fun(msg: string)
---@param label? string  prefix of every line (default `"file helper"`); a plugin that owns the program (filetree.nvim) passes its own
function M.health(ok, info, warn, label)
  label = label or "file helper"
  local s = M.state()
  if s.lost then
    warn(label .. ": the process " .. s.lost .. "; fd and Lua serve this session")
  elseif s.exe then
    local version, protocol = s.version, s.protocol
    if not s.running then
      version, protocol = M.version_of(s.exe)
    end
    local what = protocol and ("version %s, protocol %d"):format(tostring(version), protocol)
      or "version and protocol unknown (no answer to --version)"
    local line = ("%s: %s (%s; %s)"):format(
      label,
      s.running and ("running, pid " .. tostring(s.pid)) or "found, starts on first need",
      s.exe,
      what
    )
    if protocol and not M.speaks(protocol) then
      warn(
        ("%s; this lib.nvim needs protocol %d, it will not be used"):format(line, M.PROTOCOL)
          .. ' (require("filetree.native.fs.helper").build() puts a matching one there)'
      )
    else
      ok(line)
    end
  elseif s.refused then
    warn(label .. ": " .. s.off)
  else
    info(label .. ": " .. (s.off or "off"))
  end
end

return M
