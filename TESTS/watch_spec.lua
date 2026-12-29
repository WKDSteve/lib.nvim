-- Test code: when something here comes back nil -- a `pcall(require, ...)`,
-- a fixture read, a uv handle -- this file must crash and name it. The nil
-- guards LuaLS asks for below would hide the very failure it exists to report.
---@diagnostic disable: need-check-nil
-- TESTS/watch_spec.lua — lib.nvim.fs.watch
--
-- Real fs_event, real filesystem, no mocking (same philosophy as
-- curl_spec.lua's real TCP server): a temp directory is watched, a real
-- file inside it is written to, and the test polls via vim.wait for the
-- debounced callback instead of asserting on a fixed delay.
--
-- Every watcher is ARMED before the change under test is made. `start()`
-- returns as soon as libuv accepted the handle, not once the OS backend is
-- delivering: on macOS libuv registers the FSEvents stream from its own
-- CFRunLoop thread, so a write made right after `start()` can happen before
-- the stream exists and is then never reported. Racing that window is what
-- made "on_change fires after a real file write" flake on macos-latest. The
-- handshake (`H.armed_watch` in TESTS/harness.lua) is a readiness poll, not a
-- sleep: probe writes repeat until the watcher reports one, so a healthy
-- backend costs one debounce period and a backend that never delivers fails
-- loudly after its arm timeout.

return function(H)
  local eq, ok = H.eq, H.ok

  local watch = require("lib.nvim.fs.watch")
  local uv = vim.uv or vim.loop

  local EVENT_TIMEOUT_MS = 5000

  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, "p")

  ---How many recorded callbacks carried `name`.
  ---@param seen string[]
  ---@param name string
  ---@return integer
  local function count_of(seen, name)
    local n = 0
    for _, filename in ipairs(seen) do
      if filename == name then
        n = n + 1
      end
    end
    return n
  end

  ---Start an armed watcher on `dir` (the handshake lives in `H.armed_watch`); every non-probe callback lands in
  ---`seen` by the filename `on_change` got. No basename is taken here: `watch.start` reports the bare name itself,
  ---also for the Windows short-path case (`\0\name`) the runners produce.
  ---@param dir string
  ---@param debounce_ms integer
  ---@param seen string[]
  ---@return Lib.Fs.Watch.Handle
  local function armed_watch(dir, debounce_ms, seen)
    return H.armed_watch(dir, debounce_ms, function(_, filename)
      seen[#seen + 1] = filename
    end)
  end

  -- -------------------------------------------------- nonexistent path

  -- libuv reports a failed start as a `nil, err` return; the watcher must
  -- surface it instead of handing back a handle that never fires.
  do
    local missing, missing_err = watch.start(tmp .. "/does-not-exist", function() end)
    eq(missing, nil, "watch.start: nonexistent path yields no handle")
    ok(
      type(missing_err) == "string" and missing_err:find("fs_event start failed", 1, true) ~= nil,
      "watch.start: nonexistent path yields an error message"
    )
  end

  -- ------------------------------------------------------- basic callback

  local basic_seen = {}
  local handle = armed_watch(tmp, 50, basic_seen)

  vim.fn.writefile({ "changed" }, tmp .. "/watched.txt")
  ok(
    vim.wait(EVENT_TIMEOUT_MS, function()
      return count_of(basic_seen, "watched.txt") >= 1
    end, 20),
    "watch: on_change fires after a real file write"
  )

  handle.stop()

  -- --------------------------------------------------- debounce coalescing

  -- 250 ms, not tighter: the three writes below must land well inside one
  -- window even on a loaded runner.
  local coalesce_seen = {}
  local coalesce_handle = armed_watch(tmp, 250, coalesce_seen)

  -- Three writes in quick succession, well inside the debounce window —
  -- should settle into (at most) one callback, not three.
  local coalesced = tmp .. "/coalesced.txt"
  vim.fn.writefile({ "a" }, coalesced)
  vim.fn.writefile({ "ab" }, coalesced)
  vim.fn.writefile({ "abc" }, coalesced)

  -- Give the debounce window time to elapse and fire.
  vim.wait(EVENT_TIMEOUT_MS, function()
    return count_of(coalesce_seen, "coalesced.txt") >= 1
  end, 20)
  -- ... then confirm nothing further trickles in afterward (two windows).
  vim.wait(500, function()
    return false
  end, 20)

  local coalesce_calls = count_of(coalesce_seen, "coalesced.txt")
  ok(coalesce_calls >= 1, "watch: rapid writes still produce at least one callback")
  ok(coalesce_calls < 3, "watch: rapid writes coalesce into fewer callbacks than writes")

  coalesce_handle.stop()
  coalesce_handle.stop() -- idempotent: calling stop() twice must not error

  -- ------------------------------------------------------------- stop()

  -- Armed first, so "no callback after stop" is not vacuously true on a
  -- watcher that never delivered anything in the first place.
  local stop_seen = {}
  local stop_handle = armed_watch(tmp, 50, stop_seen)
  stop_handle.stop()

  vim.fn.writefile({ "after stop" }, tmp .. "/after-stop.txt")
  vim.wait(300, function()
    return false
  end, 20)
  eq(count_of(stop_seen, "after-stop.txt"), 0, "watch: stop() prevents any further callback")

  -- ------------------------------------------------- errors are reported

  -- A backend error cannot be provoked portably, so a fake `fs_event` stands in
  -- and the module's own callback is driven by hand.
  ---@param start_impl fun(self: table, path: string, flags: table, cb: function): any, any
  ---@return table fake
  local function fake_event(start_impl)
    local fake = { closed = false }
    function fake.start(self, path, flags, cb)
      fake.cb = cb
      return start_impl(self, path, flags, cb)
    end
    function fake.stop() end
    function fake.close()
      fake.closed = true
    end
    function fake.is_closing()
      return fake.closed
    end
    return fake
  end

  do
    local fake = fake_event(function()
      return 0
    end)
    local errors, changes = {}, 0
    H.with_patched(uv, "new_fs_event", function()
      return fake
    end, function()
      local wh = watch.start(tmp, function()
        changes = changes + 1
      end, {
        on_error = function(err, path)
          errors[#errors + 1] = { err, path }
        end,
      })
      ok(wh, "watch: a fake backend starts")
      eq(wh.last_error(), nil, "watch: no error before one happens")

      fake.cb("EPERM")
      vim.wait(1000, function()
        return #errors > 0
      end, 10)
      eq(#errors, 1, "watch: a backend error reaches on_error")
      eq(errors[1][1], "EPERM", "watch: on_error gets the libuv error")
      eq(errors[1][2], tmp, "watch: on_error gets the watched path")
      eq(wh.last_error(), "EPERM", "watch: last_error returns it")
      eq(changes, 0, "watch: an error is not a change")
      ok(fake.closed, "watch: an error ends the watcher")

      fake.cb("ENOSPC")
      vim.wait(1000, function()
        return #errors > 1
      end, 10)
      eq(wh.last_error(), "ENOSPC", "watch: last_error is the latest")

      -- No callback after stop().
      wh.stop()
      fake.cb("EIO")
      vim.wait(100, function()
        return false
      end, 10)
      eq(#errors, 2, "watch: on_error is silent after stop()")
    end)
  end

  -- ------------------------------------------- the watched folder goes away

  -- Before Neovim 0.13, libuv on Windows goes on reporting a folder that was deleted (by its own path in place of a
  -- name in it), and an error, without a pause: the editor hangs. The real handle, its events counted and capped, so
  -- that a failure is a red check and not a hang.
  ---@param path string
  ---@param act fun()
  ---@return integer events, string[] errors, integer changes, boolean closed
  local function events_after(path, act)
    local real = uv.new_fs_event
    local events, errors, changes, closed = 0, {}, 0, false
    local event ---@type uv.uv_fs_event_t
    H.with_patched(uv, "new_fs_event", function()
      event = assert(real())
      return {
        start = function(_, p, flags, cb)
          return event:start(p, flags, function(...)
            events = events + 1
            if events >= 500 then
              event:stop()
            end
            cb(...)
          end)
        end,
        stop = function()
          return event:stop()
        end,
        close = function()
          return event:close()
        end,
        is_closing = function()
          return event:is_closing()
        end,
      }
    end, function()
      local wh = assert(watch.start(path, function()
        changes = changes + 1
      end, {
        debounce_ms = 10,
        on_error = function(err)
          errors[#errors + 1] = err
        end,
      }))
      vim.wait(100)
      act()
      vim.wait(500, function()
        return events >= 500
      end, 10)
      vim.wait(50)
      closed = event:is_closing()
      wh.stop()
    end)
    return events, errors, changes, closed
  end

  if vim.fn.has("win32") == 1 then
    local gone = tmp .. "/gone"
    vim.fn.mkdir(gone, "p")
    local events, errors, changes, closed = events_after(gone, function()
      vim.fn.delete(gone, "rf")
    end)
    ok(events < 100, "watch: a deleted folder is not reported without end, got " .. events)
    eq(#errors, 1, "watch: the deleted folder reaches on_error once")
    ok(errors[1] and errors[1]:find("ENOENT", 1, true), "watch: ... as ENOENT")
    ok(changes >= 1, "watch: ... and it is a change, as before")
    ok(closed, "watch: ... and the handle is closed")

    -- a file whose folder is deleted: an error (EPERM) in place of the folder's path
    vim.fn.mkdir(gone, "p")
    vim.fn.writefile({ "x" }, gone .. "/file.txt")
    events, errors, changes, closed = events_after(gone .. "/file.txt", function()
      vim.fn.delete(gone, "rf")
    end)
    ok(events < 100, "watch: an error is not reported without end, got " .. events)
    ok(
      #errors >= 1 and changes >= 1 and closed,
      "watch: ... it reaches on_error, and the handle is closed"
    )

    -- a relative path can be the name of an entry too: that is a change, not the end
    local cwd = uv.cwd()
    vim.fn.mkdir(tmp .. "/same/same", "p")
    vim.cmd.cd(vim.fn.fnameescape(tmp))
    local same ---@type table
    local ran, why = pcall(function()
      same = {
        events_after("same", function()
          vim.fn.delete(tmp .. "/same/same", "rf")
        end),
      }
    end)
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    ok(ran, "watch: a relative path: " .. tostring(why))
    ok(same[3] >= 1, "watch: an entry named like the relative path is a change")
    eq(#same[2], 0, "watch: ... and no error")
    eq(same[4], false, "watch: ... and the watcher goes on")
  else
    print("n/a  watch_spec: only Windows reports a deleted folder by its own path")
  end

  do
    -- Without on_error nothing throws and the error is still kept.
    local fake = fake_event(function()
      return 0
    end)
    H.with_patched(uv, "new_fs_event", function()
      return fake
    end, function()
      local wh = watch.start(tmp, function() end)
      ok(wh, "watch: starts without on_error")
      fake.cb("EPERM")
      eq(wh.last_error(), "EPERM", "watch: last_error works without on_error")
      wh.stop()
    end)
  end

  do
    -- A start that raises names the cause (it used to be lost).
    local fake = fake_event(function()
      error("boom from backend", 0)
    end)
    H.with_patched(uv, "new_fs_event", function()
      return fake
    end, function()
      local wh, err = watch.start(tmp, function() end)
      eq(wh, nil, "watch: a raising start returns no wh")
      ok(err and err:find("boom from backend", 1, true), "watch: the start error names the cause")
      ok(fake.closed, "watch: the failed wh is closed")
    end)
    -- libuv's own refusal (`nil, err`) keeps its message too.
    local fake2 = fake_event(function()
      return nil, "ENOENT"
    end)
    H.with_patched(uv, "new_fs_event", function()
      return fake2
    end, function()
      local wh, err = watch.start(tmp .. "/missing", function() end)
      eq(wh, nil, "watch: a refused start returns no wh")
      ok(err and err:find("ENOENT", 1, true), "watch: the refusal reason is kept")
    end)
  end

  -- ------------------------------------------- the reported filename is bare

  -- What libuv reports on Windows for a directory watched through a short 8.3
  -- path (GitHub's runners): the name with a directory prefix. A plain watch
  -- hands on the last component; a recursive one keeps the relative name.
  ---@param recursive boolean
  ---@param reported string|nil
  ---@return string|nil|false # the filename on_change got; false when it was not called
  local function reported_as(recursive, reported)
    local got = false ---@type string|nil|false
    local fake = fake_event(function()
      return 0
    end)
    H.with_patched(uv, "new_fs_event", function()
      return fake
    end, function()
      local wh = watch.start(tmp, function(_, filename)
        got = filename
      end, { debounce_ms = 10, recursive = recursive })
      fake.cb(nil, reported, { change = true })
      vim.wait(1000, function()
        return got ~= false
      end, 5)
      wh.stop()
    end)
    return got
  end

  eq(
    reported_as(false, "\\0\\short.txt"),
    "short.txt",
    "watch: a Windows short-path prefix is stripped"
  )
  eq(
    reported_as(false, "sub/name.txt"),
    "name.txt",
    "watch: a plain watch reports the last component"
  )
  eq(reported_as(false, "bare.txt"), "bare.txt", "watch: a bare name is unchanged")
  eq(reported_as(false, nil), nil, "watch: no name stays nil")
  eq(
    reported_as(true, "sub/name.txt"),
    "sub/name.txt",
    "watch: a recursive watch keeps the relative name"
  )
end
