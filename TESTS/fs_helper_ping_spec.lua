-- TESTS/fs_helper_ping_spec.lua — lib.nvim.fs.helper asks a freshly started helper `ping`: one that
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
  local saved_notify = vim.notify
  local saved_env = { vim.env.STANDIN_PROTOCOL, vim.env.STANDIN_SILENT }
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

  ---Start the stand-in with a request; the answer of the start comes back synchronously.
  local function start_with(env)
    vim.env.STANDIN_PROTOCOL = env.protocol
    vim.env.STANDIN_SILENT = env.silent
    notes = {}
    helper.configure(standin)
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
    local gen = start_with({ protocol = tostring(helper.PROTOCOL) })
    ok(gen ~= nil, "protocol " .. helper.PROTOCOL .. ": the request is taken")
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

    -- ── an old helper (protocol 2): ended, told once, fs.fast goes on without it ──
    gen = start_with({ protocol = "2" })
    eq(gen, nil, "protocol 2: the request is not taken")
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
    flush()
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

    -- ── a helper that never answers: ended after the time limit, not hanging ──
    helper.PING_TIMEOUT_MS = 300
    local t0 = uv.hrtime()
    gen = start_with({ protocol = tostring(helper.PROTOCOL), silent = "1" })
    local ms = (uv.hrtime() - t0) / 1e6
    eq(gen, nil, "silent: the request is not taken")
    ok(ms < 8000, ("silent: the start gives up (took %d ms)"):format(ms))
    s = helper.state()
    ok(
      s.lost and s.lost:find("ping", 1, true) ~= nil,
      "silent: the reason names the ping: " .. tostring(s.lost)
    )
    flush()
  end)

  helper.configure(false)
  helper._command, helper.PING_TIMEOUT_MS = saved_command, saved_timeout
  vim.notify = saved_notify
  vim.env.STANDIN_PROTOCOL, vim.env.STANDIN_SILENT = saved_env[1], saved_env[2]
  if not ok_run then
    error(err, 0)
  end
end
