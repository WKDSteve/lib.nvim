-- TESTS/lock_spec.lua — lib.nvim.cross.fs.lock
--
-- A real sharing violation cannot be provoked from inside this process:
-- libuv opens files with FILE_SHARE_DELETE, so nothing we can open here
-- would block our own rename. Holding one from a second process would make
-- the suite slow, Windows-only and dependent on a spawned helper staying
-- alive. So the *probe* is tested against real files (it is pure libuv and
-- fully deterministic), and the holder lookup is tested for its contract:
-- platform gating, parsing, and never leaving the file parked aside.

return function(H)
  local eq, ok = H.eq, H.ok

  local lock = require("lib.nvim.cross.fs.lock")
  local is_windows = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  dir = dir .. "/"

  ---@param path string
  ---@param text string
  local function write_file(path, text)
    vim.fn.writefile({ text }, path)
  end

  -- ------------------------------------------------------------- M.probe

  -- An unlocked file probes clean AND survives unchanged: the probe renames
  -- it aside, so a bug here would silently park the user's file under
  -- ".libnvim-lockprobe" — the one failure mode this module must never have.
  do
    local path = dir .. "unlocked.txt"
    write_file(path, "payload")

    local pok, perr = lock.probe(path)
    eq(pok, true, "probe: an unlocked file is renameable")
    eq(perr, nil, "probe: no error for an unlocked file")
    eq(vim.fn.filereadable(path), 1, "probe: file is restored under its original name")
    eq(vim.fn.filereadable(path .. ".libnvim-lockprobe"), 0, "probe: no probe artifact left behind")
    eq(table.concat(vim.fn.readfile(path), "\n"), "payload", "probe: content untouched")
  end

  -- A missing file is a failure, not a crash, and reports libuv's own code.
  do
    local pok, perr = lock.probe(dir .. "does_not_exist.txt")
    eq(pok, false, "probe: a missing file cannot be renamed")
    ok(tostring(perr):match("^ENOENT") ~= nil, "probe: surfaces the libuv code: " .. tostring(perr))
  end

  -- A file parked by an earlier probe that could not put it back is the only copy there is.
  do
    local path = dir .. "parked.txt"
    write_file(path, "new")
    write_file(path .. ".libnvim-lockprobe", "parked")
    eq(lock.probe(path), true, "probe: works beside a parked file")
    eq(vim.fn.readfile(path)[1], "new", "probe: the file itself is back")
    eq(
      (H.read_lines(path .. ".libnvim-lockprobe"))[1],
      "parked",
      "probe: a file parked by an earlier probe is not replaced"
    )
    eq(#vim.fn.readdir(dir, "v:val =~ '^parked'"), 2, "probe: no further artifact")
  end

  -- ---------------------------------------------------------- M.supported

  eq(lock.supported(), is_windows, "supported() tracks the platform")

  -- ----------------------------------------------------------- M.who / report

  -- Off Windows the lookup must fail loudly rather than pretend nothing holds
  -- the file — "no holders" and "cannot tell" are different answers.
  if not is_windows then
    local called, got_holders, got_err = false, nil, nil
    lock.who(dir .. "unlocked.txt", function(h, e)
      called, got_holders, got_err = true, h, e
    end)
    eq(called, true, "who: calls back synchronously when unsupported")
    eq(got_holders, nil, "who: no holder list off Windows")
    ok(got_err ~= nil, "who: reports why the lookup is unavailable")
  else
    -- On Windows the query is a real PowerShell round-trip. An unlocked file
    -- must come back with an empty list (not an error), which also proves the
    -- "NO_HOLDER" sentinel is understood.
    local path = dir .. "unlocked.txt"
    local done, holders, werr = false, nil, nil
    lock.who(path, function(h, e)
      holders, werr, done = h, e, true
    end)
    -- Wait on the callback, not on a clock: a cold PowerShell on a loaded CI
    -- runner has needed far longer than the desktop's second or two (the
    -- lookup flaked at 20 s). `who` kills the process and answers with an
    -- error at its own 60 s timeout, so 90 s only ever expires when the
    -- callback truly never comes -- which still fails this spec.
    vim.wait(90000, function()
      return done
    end, 20)
    eq(done, true, "who: the lookup calls back within the timeout")
    eq(werr, nil, "who: an unlocked file is not an error: " .. tostring(werr))
    ok(type(holders) == "table" and #holders == 0, "who: an unlocked file has no holders")

    -- The lookup runs in its own folder: started from Neovim's cwd it held
    -- that folder (on Windows a cwd is a handle), which is the case folder a
    -- caller has just failed to move, and blocked the user's next try.
    do
      local seen
      H.with_patched(vim, "system", function(_, opts, on_exit)
        seen = opts
        on_exit({ code = 0, stdout = "NO_HOLDER", stderr = "" })
        return {}
      end, function()
        lock.who(path, function() end)
      end)
      ok(type(seen) == "table" and type(seen.cwd) == "string", "who: the lookup gets a cwd")
      ok(
        vim.fs.normalize(seen.cwd):lower() ~= vim.fs.normalize(vim.fn.getcwd()):lower(),
        "who: the lookup does not run in Neovim's cwd: " .. tostring(seen and seen.cwd)
      )
    end

    -- The timeout is the lookup's own: a lookup that cannot finish in time is
    -- answered with an error rather than never.
    local tdone, tholders, terr = false, nil, nil
    lock.who(path, function(h, e)
      tholders, terr, tdone = h, e, true
    end, { timeout = 1 })
    vim.wait(90000, function()
      return tdone
    end, 20)
    eq(tdone, true, "who: a timed-out lookup still calls back")
    eq(tholders, nil, "who: a timed-out lookup has no holder list")
    ok(
      tostring(terr):find("timed out", 1, true) ~= nil,
      "who: the error says it timed out: " .. tostring(terr)
    )
  end

  -- report() stitches probe + holders into one block regardless of platform.
  do
    local path = dir .. "unlocked.txt"
    local lines, done = nil, false
    lock.report(path, function(l)
      lines, done = l, true
    end)
    vim.wait(90000, function()
      return done
    end, 20)
    eq(done, true, "report: calls back")
    local text = table.concat(lines or {}, "\n")
    ok(text:find("rename probe:", 1, true) ~= nil, "report: includes the probe section")
    ok(text:find(path, 1, true) ~= nil, "report: names the path")
    if is_windows then
      ok(text:find("handle holders", 1, true) ~= nil, "report: includes the holder section")
    end
  end

  -- The script is a file of the plugin: nothing is written and started from a folder of the user.
  do
    local ran, opts
    H.with_patched(vim.fn, "has", function(what)
      return what == "win32" and 1 or 0
    end, function()
      H.with_patched(vim, "system", function(argv, o)
        ran, opts = argv, o
      end, function()
        lock.who(dir .. "unlocked.txt", function() end)
      end)
    end)
    eq(ran[4], "-File", "who: a script file")
    local script = vim.fs.normalize(ran[5])
    ok(
      vim.endswith(script, "lua/lib/nvim/cross/fs/lock/lock.ps1"),
      "who: the script of the plugin: " .. script
    )
    ok(vim.uv.fs_stat(script) ~= nil, "who: it is there")
    ok(
      not vim.startswith(script, vim.fs.normalize(vim.fn.stdpath("cache"))),
      "who: not from the cache folder"
    )
    ok(
      opts.cwd ~= vim.fs.dirname(dir .. "unlocked.txt"),
      "who: not started in the folder asked about"
    )
    for _, word in ipairs({ "-ExecutionPolicy", "Bypass", "-Command", "-EncodedCommand" }) do
      ok(not vim.tbl_contains(ran, word), "who: without " .. word)
    end
  end

  -- What the answer means: nobody only when the script says so; a script that never ran is not "nobody".
  do
    local function answer(result)
      local holders, err, done = nil, nil, false
      H.with_patched(vim.fn, "has", function(what)
        return what == "win32" and 1 or 0
      end, function()
        H.with_patched(vim, "system", function(_, _, on_exit)
          on_exit(result)
        end, function()
          lock.who(dir .. "unlocked.txt", function(h, e)
            holders, err, done = h, e, true
          end)
          vim.wait(2000, function()
            return done
          end, 5)
        end)
      end)
      return holders, err
    end
    local holders, err =
      answer({ code = 0, stdout = "LIB_PS_STARTED\r\nNO_HOLDER\r\n", stderr = "" })
    ok(holders and #holders == 0 and err == nil, "who: nobody")
    holders, err =
      answer({ code = 0, stdout = "LIB_PS_STARTED\r\n7\tnvim\tNeovim\r\n", stderr = "" })
    ok(
      holders and holders[1].pid == 7 and #holders == 1 and err == nil,
      "who: the marker is no holder"
    )
    holders, err = answer({ code = 0, stdout = "", stderr = "" })
    ok(holders == nil and (err or ""):find("no answer", 1, true), "who: silence is not nobody")
    holders, err = answer({ code = 1, stdout = "", stderr = "anything else" })
    ok(holders == nil and (err or ""):find("did not run", 1, true), "who: a script that never ran")
    err = select(
      2,
      answer({ code = 1, stdout = "", stderr = "FullyQualifiedErrorId : Unauthoriz\r\nedAccess" })
    )
    ok(
      (err or ""):find("execution policy", 1, true),
      "who: a wrapped refusal is named: " .. tostring(err)
    )
  end

  -- The real lookup under a policy set for the started program only (this run may carry Bypass in its environment):
  -- RemoteSigned runs the local script, Restricted refuses it and `who` says so.
  if is_windows then
    local path = dir .. "it\226\128\153s 'held'.txt"
    write_file(path, "held")
    local handle = assert(vim.uv.fs_open(path, "r", 420))
    local function who(policy)
      local before = vim.env.PSExecutionPolicyPreference
      vim.env.PSExecutionPolicyPreference = policy
      local done, holders, werr = false, nil, nil
      lock.who(path, function(h, e)
        holders, werr, done = h, e, true
      end)
      vim.env.PSExecutionPolicyPreference = before
      vim.wait(90000, function()
        return done
      end, 20)
      return holders, werr
    end

    local holders, werr = who("RemoteSigned")
    eq(werr, nil, "who: runs under the policy RemoteSigned: " .. tostring(werr))
    local pids = vim.tbl_map(function(h)
      return h.pid
    end, holders or {})
    ok(vim.tbl_contains(pids, vim.uv.os_getpid()), "who: this Neovim holds the file")

    local none, refused = who("Restricted")
    eq(none, nil, "who: no answer under Restricted")
    ok(
      (refused or ""):find("execution policy", 1, true),
      "who: says that the policy refused it: " .. tostring(refused)
    )

    -- A lookup that fails must not go on to answer "nobody": the script, each time with one call made to fail.
    local source = debug.getinfo(lock.who, "S").source:sub(2)
    local script =
      table.concat(vim.fn.readfile(vim.fn.fnamemodify(source, ":p:h") .. "/lock.ps1"), "\n")
    local exe = vim.fn.executable("pwsh") == 1 and "pwsh" or "powershell"
    for name, change in pairs({
      ["the lookup throws"] = {
        "Guid.NewGuid().ToString()) != 0",
        "Guid.NewGuid().ToString()) == 0",
      },
      ["the second RmGetList fails"] = {
        "info, ref rebootReasons);",
        "info, ref rebootReasons) + 1;",
      },
    }) do
      local from, to = script:find(change[1], 1, true)
      ok(from ~= nil, name .. ": the line to change is there")
      local broken = dir .. "broken.ps1"
      vim.fn.writefile(
        vim.split(script:sub(1, from - 1) .. change[2] .. script:sub(to + 1), "\n"),
        broken
      )
      local res = vim
        .system({ exe, "-NoProfile", "-NonInteractive", "-File", broken, "-Path", path }, {
          text = true,
          env = { PSExecutionPolicyPreference = "RemoteSigned" },
        })
        :wait(90000)
      ok(res.code ~= 0, name .. ": the exit says that it failed")
      ok(
        not (res.stdout or ""):find("NO_HOLDER", 1, true),
        name .. ": no answer " .. tostring(res.stdout)
      )
    end
    vim.uv.fs_close(handle)
  end

  -- A PowerShell that cannot be started is an answer, not an error out of `who`; a folder exists.
  do
    local got
    H.with_patched(vim.fn, "has", function(what)
      return what == "win32" and 1 or 0
    end, function()
      H.with_patched(vim, "system", function()
        error("ENOENT: no such file or directory")
      end, function()
        lock.report(dir .. "unlocked.txt", function(lines)
          got = table.concat(lines, "\n")
        end)
      end)
    end)
    ok(got and got:find("could not be started", 1, true), "report: says that PowerShell is missing")
    -- Nobody is not the answer for a folder: Windows does not say who holds one.
    H.with_patched(vim.fn, "has", function(what)
      return what == "win32" and 1 or 0
    end, function()
      H.with_patched(vim, "system", function()
        error("no lookup for a folder")
      end, function()
        lock.report((dir:gsub("/$", "")), function(lines)
          got = table.concat(lines, "\n")
        end)
      end)
    end)
    ok(got:find("exists: yes", 1, true) ~= nil, "report: a folder exists")
    ok(got:find("holders of files only", 1, true) ~= nil, "report: no holders of a folder")
  end

  -- The probe must not disturb an open uv handle on an unrelated file, i.e.
  -- it acts on exactly the path it was given.
  do
    local neighbour = dir .. "neighbour.txt"
    write_file(neighbour, "keep")
    local target = dir .. "target.txt"
    write_file(target, "move me")
    lock.probe(target)
    eq(vim.fn.filereadable(neighbour), 1, "probe: leaves neighbouring files alone")
    eq(table.concat(vim.fn.readfile(neighbour), "\n"), "keep", "probe: neighbour content untouched")
  end
end
