-- TESTS/fs_helper_ping_spec.lua — lib.nvim.fs.helper checks a program with `--version` before it starts
-- it (asynchronously: the request that triggers the check goes to the next tier, the helper starts
-- when the answer is good, and the editor loop is never held): one that
-- speaks another protocol (an old helper-v0.1.0 below stdpath("data") speaks 2) or never answers is
-- ended, reported once, and lib.nvim.fs.fast lists without it; `:checkhealth` names version and
-- protocol. The helper is a Lua stand-in run through this Neovim (TESTS/fixtures/fs_helper_standin.lua),
-- so this runs without filetree.nvim's Rust build.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop

  local helper = require("lib.nvim.fs.helper")
  local fast = require("lib.nvim.fs.fast")

  local this = debug.getinfo(1, "S").source:sub(2)
  local standin = vim.fn.fnamemodify(this, ":p:h") .. "/fixtures/fs_helper_standin.lua"
  ok(uv.fs_stat(standin) ~= nil, "the stand-in is there: " .. standin)

  local saved_command, saved_timeout = helper._command, helper.PING_TIMEOUT_MS
  local saved_retry = helper.PING_RETRY_TIMEOUT_MS
  local saved_pause = helper.PING_RETRY_PAUSE_MS
  local saved_notify = vim.notify
  -- the program here is the Lua stand-in; on the workstation no path is used at all
  -- (fs_helper_workstation_spec.lua)
  local saved_role = vim.env.NVIM_MACHINE_ROLE
  vim.env.NVIM_MACHINE_ROLE = nil
  local saved_env = { vim.env.STANDIN_PROTOCOL, vim.env.STANDIN_SILENT, vim.env.STANDIN_DELAY_MS }
  local notes = {}
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.notify = function(msg, level)
    notes[#notes + 1] = { msg = msg, level = level }
  end
  ---@diagnostic disable-next-line: duplicate-set-field
  helper._command = function(exe)
    return { vim.v.progpath, "-n", "--clean", "--headless", "-l", exe }
  end

  local function health_lines()
    local lines = {}
    local function say(kind)
      return function(msg)
        lines[#lines + 1] = kind .. " " .. msg
      end
    end
    helper.health(say("ok"), say("info"), say("warn"))
    return lines
  end

  ---Start the stand-in with a request: the first request only starts the `--version` check and is not
  ---taken (nil); `settle` then waits for what the check decides (helper running, or lost, or a slow miss).
  local function start_with(env)
    vim.env.STANDIN_PROTOCOL = env.protocol
    vim.env.STANDIN_SILENT = env.silent
    vim.env.STANDIN_DELAY_MS = env.delay
    notes = {}
    helper.configure(standin)
    return helper.request("size", vim.fn.getcwd(), function() end)
  end

  ---Wait until the check of the last start is over; true when the helper runs afterwards.
  local function settle()
    vim.wait(20000, function()
      local st = helper.state()
      return not st.checking
    end, 10)
    vim.wait(20000, function()
      local st = helper.state()
      return st.running or st.lost ~= nil or not st.checking
    end, 10)
    return helper.state().running
  end

  ---A request that is taken (the check is done and the helper warmed up).
  local function taken(env)
    local first = start_with(env)
    eq(first, nil, "the first request goes to the next tier while the program is checked")
    settle()
    return helper.request("size", vim.fn.getcwd(), function() end)
  end

  -- `vim.notify` from `lose` runs scheduled
  local function flush()
    vim.wait(200, function()
      return #notes > 0
    end, 10)
  end

  local ok_run, err = pcall(function()
    -- ── a helper of the protocol this module speaks: kept ────────────────────
    helper.PING_TIMEOUT_MS = 10000
    local t_start = uv.hrtime()
    local gen = taken({ protocol = tostring(helper.PROTOCOL) })
    ok(gen ~= nil, "protocol " .. helper.PROTOCOL .. ": the next request is taken")
    ok((uv.hrtime() - t_start) / 1e6 < 15000, "protocol: the start check is bounded")
    local s = helper.state()
    eq(s.running, true, "protocol " .. helper.PROTOCOL .. ": the helper runs")
    eq(s.protocol, helper.PROTOCOL, "state: the protocol from ping")
    eq(s.version, "0.0.0-standin", "state: the version from ping")
    local lines = health_lines()
    ok(
      lines[1]
        and lines[1]:find("^ok file helper: running") ~= nil
        and lines[1]:find("version 0.0.0-standin, protocol " .. helper.PROTOCOL, 1, true) ~= nil,
      "health of a running helper names version and protocol: " .. tostring(lines[1])
    )
    helper.stop()
    lines = health_lines()
    ok(
      lines[1]
        and lines[1]:find("^ok file helper: found") ~= nil
        and lines[1]:find("version 0.0.0-standin, protocol " .. helper.PROTOCOL, 1, true) ~= nil,
      "health of a helper not running asks --version: " .. tostring(lines[1])
    )

    -- ── a newer protocol that holds everything of this one ───────────────────
    ok(
      taken({ protocol = tostring(helper.NEWEST_PROTOCOL) }) ~= nil,
      "protocol " .. helper.NEWEST_PROTOCOL .. ": the request is taken"
    )
    eq(helper.state().protocol, helper.NEWEST_PROTOCOL, "state: the newer protocol")
    lines = health_lines()
    ok(
      (lines[1] or ""):find("^ok file helper: running") ~= nil,
      "health takes it too: " .. tostring(lines[1])
    )
    eq(#notes, 0, "nothing was told about it")
    helper.stop()
    eq(helper.speaks(helper.NEWEST_PROTOCOL + 1), false, "one after that is not taken")
    eq(helper.speaks(nil), false, "nor no protocol at all")

    -- ── the start never holds the editor loop ────────────────────────────────
    -- A program that needs 1500 ms for its answer: the request that triggers the start returns at
    -- once (before the change `request()` waited for the `ping` here).
    helper.PING_TIMEOUT_MS = 10000
    local t_block = uv.hrtime()
    gen = start_with({ protocol = tostring(helper.PROTOCOL), delay = "1500" })
    local block_ms = (uv.hrtime() - t_block) / 1e6
    eq(gen, nil, "async start: the request is not taken while the program is checked")
    ok(block_ms < 500, ("async start: request() returns at once (took %d ms)"):format(block_ms))
    eq(helper.state().checking, true, "async start: the check is under way")
    ok(settle(), "async start: the helper runs once the answer is good")
    helper.stop()

    -- ── an old helper (protocol 2): ended, told once, fs.fast goes on without it ──
    gen = start_with({ protocol = "2" })
    eq(gen, nil, "protocol 2: the request is not taken")
    settle()
    s = helper.state()
    eq(s.running, false, "protocol 2: the helper does not run")
    ok(
      s.lost and s.lost:find("protocol 2", 1, true) ~= nil,
      "protocol 2: the reason names the protocol: " .. tostring(s.lost)
    )
    eq((helper.available()), false, "protocol 2: not available for the rest of the session")
    flush()
    eq(#notes, 1, "protocol 2: the user is told once")
    eq(helper.request("size", ".", function() end), nil, "a second request: not taken")
    -- a second notice would be scheduled too: give it the time to arrive
    vim.wait(50)
    eq(#notes, 1, "protocol 2: still told only once")
    ok(
      fast.tier() ~= "helper",
      "protocol 2: fs.fast lists with the next tier: " .. tostring(fast.tier())
    )
    -- checkhealth before a start: the program says protocol 2 to --version
    vim.env.STANDIN_PROTOCOL = "2"
    helper.configure(standin)
    lines = health_lines()
    ok(
      lines[1]
        and lines[1]:find("^warn file helper: found") ~= nil
        and lines[1]:find("protocol 2", 1, true) ~= nil,
      "health of an old helper warns with its protocol: " .. tostring(lines[1])
    )

    -- ── a helper that ends: state() forgets what it said to ping ─────────────
    helper.PING_TIMEOUT_MS = 10000
    ok(taken({ protocol = tostring(helper.PROTOCOL) }) ~= nil, "ended: the request is taken")
    s = helper.state()
    eq(s.protocol, helper.PROTOCOL, "ended: running first, with its protocol")
    uv.kill(s.pid, "sigkill")
    vim.wait(5000, function()
      return not helper.state().running
    end, 20)
    s = helper.state()
    eq(s.running, false, "ended: no longer running")
    eq(s.protocol, nil, "ended: no protocol of a helper that is gone")
    eq(s.version, nil, "ended: no version of a helper that is gone")
    flush()

    -- ── a slow first start: no loss, the next start waits longer ─────────────
    helper.PING_TIMEOUT_MS, helper.PING_RETRY_TIMEOUT_MS = 300, 15000
    helper.PING_RETRY_PAUSE_MS = 0
    gen = start_with({ protocol = tostring(helper.PROTOCOL), delay = "1500" })
    eq(gen, nil, "slow: the first request goes to the next tier")
    settle()
    eq((helper.available()), true, "slow: still available after one late answer")
    eq(helper.state().lost, nil, "slow: not lost")
    eq(
      helper.request("size", vim.fn.getcwd(), function() end),
      nil,
      "slow: the second check starts, that request goes on too"
    )
    ok(settle(), "slow: the second check waits longer and the helper runs")
    gen = helper.request("size", vim.fn.getcwd(), function() end)
    ok(gen ~= nil, "slow: the next request is taken")
    flush()
    eq(#notes, 0, "slow: nobody is told about a late first answer")

    -- ── a helper that never answers: ended after the time limit, not hanging ──
    helper.PING_TIMEOUT_MS, helper.PING_RETRY_TIMEOUT_MS = 300, 300
    helper.PING_RETRY_PAUSE_MS = 0
    local t0 = uv.hrtime()
    gen = start_with({ protocol = tostring(helper.PROTOCOL), silent = "1" })
    eq(gen, nil, "silent: the request is not taken")
    settle()
    eq((helper.available()), true, "silent: one miss is not a loss yet")
    gen = helper.request("size", vim.fn.getcwd(), function() end)
    settle()
    local ms = (uv.hrtime() - t0) / 1e6
    eq(gen, nil, "silent: the second request is not taken either")
    ok(ms < 8000, ("silent: both starts give up (took %d ms)"):format(ms))
    s = helper.state()
    ok(
      s.lost and s.lost:find("--version", 1, true) ~= nil,
      "silent: after the second miss it is lost, and the reason names the check: "
        .. tostring(s.lost)
    )
    flush()

    -- ── right after a miss: no second wait, the next request goes on at once ──
    -- (a tree lists and watches in a row: a hanging helper must cost one limit, not both)
    helper.PING_TIMEOUT_MS, helper.PING_RETRY_TIMEOUT_MS = 300, 3000
    helper.PING_RETRY_PAUSE_MS = 60000
    t0 = uv.hrtime()
    gen = start_with({ protocol = tostring(helper.PROTOCOL), silent = "1" })
    eq(gen, nil, "pause: the first request is not taken")
    settle()
    local first_ms = (uv.hrtime() - t0) / 1e6
    t0 = uv.hrtime()
    gen = helper.request("size", vim.fn.getcwd(), function() end)
    local second_ms = (uv.hrtime() - t0) / 1e6
    eq(gen, nil, "pause: the second request goes to the next tier")
    eq(helper.state().checking, false, "pause: and starts no second check")
    ok(
      second_ms < 200,
      ("pause: the second request does not wait again (first %d ms, second %d ms)"):format(
        first_ms,
        second_ms
      )
    )
    eq((helper.available()), true, "pause: still available, the retry comes later")
    eq(helper.state().lost, nil, "pause: not lost")
    -- once the pause is over the retry runs (and here, silent again, loses it)
    helper.PING_RETRY_PAUSE_MS, helper.PING_RETRY_TIMEOUT_MS = 0, 300
    eq(helper.request("size", vim.fn.getcwd(), function() end), nil, "pause over: retried")
    settle()
    ok(helper.state().lost ~= nil, "pause over: a second miss loses it")
    flush()
  end)

  helper.configure(false)
  helper._command, helper.PING_TIMEOUT_MS = saved_command, saved_timeout
  helper.PING_RETRY_TIMEOUT_MS, helper.PING_RETRY_PAUSE_MS = saved_retry, saved_pause
  vim.notify = saved_notify
  vim.env.STANDIN_PROTOCOL, vim.env.STANDIN_SILENT = saved_env[1], saved_env[2]
  vim.env.STANDIN_DELAY_MS = saved_env[3]
  vim.env.NVIM_MACHINE_ROLE = saved_role
  if not ok_run then
    error(err, 0)
  end
end
