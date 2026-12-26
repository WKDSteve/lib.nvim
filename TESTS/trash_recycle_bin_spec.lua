-- TESTS/trash_recycle_bin_spec.lua -- lib.nvim.fs.trash.recycle_bin: what Windows would delete for good stays.
--
-- PowerShell is a stand-in that moves an item into a folder `bin` or deletes it, as Windows does, and says "done" in
-- both cases. So this runs on every system and never touches a real trash. On Windows the two functions that find out
-- about the bin run for real, too; they only read.

---@param H table
return function(H)
  local eq, ok = H.eq, H.ok
  local function same(a, b, msg)
    eq(vim.inspect(a), vim.inspect(b), msg)
  end
  local uv = vim.uv or vim.loop
  local root = vim.fs.normalize(vim.fn.tempname(), { expand_env = false })
  vim.fn.mkdir(root .. "/bin", "p")
  local function at(name)
    return root .. "/" .. name
  end
  local function put(name, text)
    vim.fn.mkdir(vim.fs.dirname(at(name)), "p")
    vim.fn.writefile({ text }, at(name), "b")
  end
  local function cat(name)
    return uv.fs_stat(at(name)) and vim.fn.readfile(at(name))[1]
  end
  local function ls(name)
    local out = {}
    for entry in vim.fs.dir(at(name)) do
      out[#out + 1] = entry
    end
    table.sort(out)
    return out
  end

  -- ── the stand-ins ─────────────────────────────────────────────────────────
  local function empty_bin()
    vim.fn.delete(at("bin"), "rf")
    vim.fn.mkdir(at("bin"), "p")
  end
  local system = "windows"
  local saved = {}
  for _, name in ipairs({
    "lib.nvim.fs.trash",
    "lib.nvim.fs.trash.recycle_bin",
    "lib.nvim.cross.platform.is_windows",
    "lib.nvim.cross.platform.is_macos",
    "lib.nvim.cross.platform.is_linux",
    "lib.nvim.cross.platform.is_wsl",
  }) do
    saved[name] = require(name)
    local is = name:match("%.is_(%a+)$")
    package.loaded[name] = is
        and function()
          return system == is or (is == "linux" and system == "wsl")
        end
      or nil
  end
  local run_argv = require("lib.nvim.cross.run_argv")
  local real = {
    blocking = run_argv.run_blocking_result,
    async = run_argv.run_async_captured,
    link = uv.fs_link,
    lstat = uv.fs_lstat,
    stat = uv.fs_stat,
    realpath = uv.fs_realpath,
    executable = vim.fn.executable,
  }

  local has_bin, bin_size = true, 1000
  local claims = true -- what the program says of an item it took
  local answer ---@type table?  what the program does instead of anything else
  local meanwhile ---@type fun()?  when the program is done, before it answers
  local wait_for ---@type fun(done: fun())?
  local scripts = {}
  local function weight(path)
    local sum = 0
    for name, kind in vim.fs.dir(path, { depth = 9 }) do
      sum = sum + (kind == "file" and real.stat(path .. "/" .. name).size or 0)
    end
    return sum
  end
  local function powershell(script)
    scripts[#scripts + 1] = script
    local out = {}
    local used = tonumber(script:match("^%$used = @{C=%[int64%](%d+)}; "))
    used = used or assert(script:find("^%$used = @{}; ")) and 0
    for item in assert(script:match("%$targets = @(%b())")):gmatch("@{Path=[^}]*}") do
      local path = item:match("Path='([^']*)'"):gsub("\\", "/")
      local checked = item:find("Drive='C'", 1, true)
      local size = tonumber(item:match("Size=(%d+)") or 0)
      if item:find("Folder=$true", 1, true) then
        ok(script:find("function Get-Size(", 1, true), "the function it calls is in the script")
        size = weight(path)
      end
      if checked then
        ok(script:find("function Get-Bin(", 1, true), "the function it calls is in the script")
      end
      local limit = has_bin and bin_size or 0
      local held = limit == 0 and item:find("Held=$true", 1, true)
      if checked and not held and size >= limit - used then
        out[#out + 1] = { Ok = false, NoBin = true, Full = used > 0 }
      else
        if has_bin and not path:find("lost", 1, true) and not item:find("Gone=$true", 1, true) then
          assert(uv.fs_rename(path, at("bin/" .. vim.fs.basename(path))))
        else
          eq(vim.fn.delete(path, "rf"), 0, "the stand-in deletes")
        end
        out[#out + 1] = claims and { Ok = true, Drive = checked and "C", Size = size }
          or { Ok = false, Err = "said no" }
        used = used + (checked and size or 0)
      end
    end
    if meanwhile then
      meanwhile()
    end
    return vim.json.encode(out)
  end
  local function result(argv)
    if argv[1] == "wslpath" then
      return { ok = true, code = 0, stdout = argv[3]:gsub("/", "\\") .. "\n", stderr = "" }
    end
    eq(argv[1], system == "wsl" and "powershell.exe" or "powershell", "the program")
    return answer or { ok = true, code = 0, stdout = powershell(argv[#argv]), stderr = "" }
  end
  run_argv.run_blocking_result = result
  run_argv.run_async_captured = function(argv, done)
    local res = result(argv)
    local function deliver()
      vim.schedule(function()
        done(res.ok, res.stdout, res.code, res.stderr)
      end)
    end
    if wait_for and argv[1] ~= "wslpath" then
      wait_for(deliver)
    else
      deliver()
    end
  end

  local bin = require("lib.nvim.fs.trash.recycle_bin")
  local trash = require("lib.nvim.fs.trash")
  local real_drive_of, real_counts, real_handles = bin.drive_of, bin.counts_links, bin.handles
  local drive = "C" ---@type string?
  bin.drive_of = function()
    return drive
  end
  bin.counts_links = function()
    return system == "windows"
  end

  ---Send `names`; the results.
  local function send(names, opts)
    scripts = {}
    local got
    bin.send(vim.tbl_map(at, names), function(results)
      got = results
    end, opts)
    vim.wait(5000, function()
      return got ~= nil
    end, 5)
    assert(got, "no answer")
    eq(#got, #names, "one result for each")
    return got
  end
  local function fates(names, opts)
    return vim.tbl_map(function(r)
      return r.no_trash or (r.ok and "trashed" or "failed")
    end, send(names, opts))
  end

  local passed, err = pcall(function()
    -- ── one file ────────────────────────────────────────────────────────────
    put("a/x", "X")
    same(fates({ "a/x" }), { "trashed" }, "a file")
    eq(cat("bin/x"), "X", "a file: it is in the bin")
    eq(uv.fs_lstat(at("bin/x")).nlink, 1, "a file: as the only link")
    same(ls("a"), {}, "a file: nothing is left beside it")
    eq(scripts[1]:find("Get-Bin 'C'", 1, true), nil, "a file: the drive is not looked at")

    for _, how in ipairs({ "trash", "trash_blocking" }) do
      put("a/lost", "L")
      local got
      if how == "trash" then
        trash.trash(at("a/lost"), function(...)
          got = { ... }
        end)
        vim.wait(5000, function()
          return got ~= nil
        end, 5)
      else
        got = { trash.trash_blocking(at("a/lost")) }
      end
      eq(got[1], false, how .. ": deleted for good is no success")
      ok(got[2]:find("there is no trash for it", 1, true), how .. ": the reason")
      eq(got[3].no_trash, "put back", how .. ": said in a field of its own")
      eq(got[3].path, at("a/lost"), how .. ": where it lies")
      eq(cat("a/lost"), "L", how .. ": whole")
      same(ls("a"), { "lost" }, how .. ": nothing else is left there")
      if how == "trash_blocking" then
        put("a/y", "Y")
        eq(trash.trash_blocking(at("a/y")), true, how .. ": with a bin")
        eq(select(2, trash.trash_blocking(at("a/y"))), "there is no such file or folder", how)
      end
    end
    vim.fn.delete(at("a"), "rf")

    -- ── what the program says does not count ────────────────────────────────
    claims = false
    put("a/x", "X")
    same(fates({ "a/x" }), { "trashed" }, "a failure reported for a file in the bin")
    claims = true
    put("a/lost", "OLD")
    meanwhile = function()
      meanwhile = nil
      put("a/lost", "NEW")
    end
    local r = send({ "a/lost" })[1]
    eq(r.no_trash, nil, "something new lies at the place: nothing to ask")
    eq(cat("a/lost"), "NEW", "... it is not overwritten")
    eq(vim.fn.readfile(r.path)[1], "OLD", "... the old one is where the result says")
    vim.fn.delete(at("a"), "rf")
    for _, broken in ipairs({
      { ok = false, code = 1, stdout = "", stderr = "no such program" },
      { ok = true, code = 0, stdout = "{", stderr = "" },
      { ok = true, code = 0, stdout = "[3]", stderr = "" },
      { ok = true, code = 0, stdout = "3", stderr = "" },
    }) do
      answer = broken
      put("a/x", "X")
      put("a/dir/in", "IN")
      same(fates({ "a/x", "a/dir" }), { "failed", "failed" }, "no answer of the program")
      same(ls("a"), { "dir", "x" }, "... both are there, no link beside")
    end
    ok(send({ "a/dir" })[1].err:find("could not be read", 1, true), "... a reason is given")
    answer = nil
    wait_for = function()
      error("boom")
    end
    local late
    bin.send({ at("a/dir") }, function(results)
      late = results
    end)
    wait_for = nil
    eq(late, nil, "the program cannot be started: no answer before the call has returned")
    vim.wait(5000, function()
      return late ~= nil
    end, 5)
    ok(late[1].err:find("boom", 1, true), "... but one after it")
    empty_bin()

    -- ── the program may still be at it ──────────────────────────────────────
    answer = { ok = false, code = 124, stdout = "", stderr = "timed out" }
    put("a/x", "X")
    late = send({ "a/x" })[1]
    eq(late.ok, false, "a timeout")
    eq(cat("a/x"), "X", "... the file is there")
    eq(
      vim.fn.readfile(late.path)[1],
      "X",
      "... the second link stays, the program may still take it"
    )
    ok(late.path:find(".keep-", 1, true), "... that is where the result points")
    answer = nil
    vim.fn.delete(at("a"), "rf")

    -- ── names Windows reads as another one ──────────────────────────────────
    put("a/x", "X")
    uv.fs_lstat = function(path) -- there, as in WSL
      return real.lstat((path:gsub("[. ]+$", ""):gsub("[. ]+/", "/")))
    end
    for _, name in ipairs({ "a/x.", "a/x ", "a./x" }) do
      for _, unchecked in ipairs({ false, true }) do
        local other = send({ name }, { unchecked = unchecked })[1]
        ok((other.err or ""):find("as another one", 1, true), "not sent: " .. name)
      end
      eq(#scripts, 0, "... no program: " .. name)
    end
    uv.fs_lstat = real.lstat
    eq(cat("a/x"), "X", "... the item beside it is still there")
    vim.fn.delete(at("a"), "rf")

    -- ── Neovim is left meanwhile ────────────────────────────────────────────
    local function leave()
      vim.api.nvim_exec_autocmds("VimLeavePre", { group = "lib.nvim.fs.trash.recycle_bin" })
    end
    vim.fn.delete(at("a"), "rf")
    put("a/lost", "L")
    wait_for = function(done)
      vim.defer_fn(done, 100)
    end
    late = nil
    bin.send({ at("a/lost") }, function(results)
      late = results
    end)
    ok(ls("a")[1]:find("^lost%.keep%-"), "left while the program runs: the second link is there")
    local began = uv.hrtime()
    leave()
    same(ls("a"), { "lost" }, "... it is waited for, the file is back and nothing beside it")
    eq(late and late[1].no_trash, "put back", "... with the answer")
    ok((uv.hrtime() - began) / 1e6 < bin.LEAVE_MS - 1000, "... no longer than it takes")
    local done_later
    wait_for = function(done)
      done_later = done
    end
    bin.LEAVE_MS = 50
    bin.send({ at("a/lost") }, function(results)
      late = results
    end)
    leave()
    eq(cat("a/" .. ls("a")[1]), "L", "it takes too long: the second link stays, whole")
    late, wait_for = nil, nil
    done_later()
    vim.wait(5000, function()
      return late ~= nil
    end, 5)
    began = uv.hrtime()
    bin.LEAVE_MS = 5000
    leave()
    ok((uv.hrtime() - began) / 1e6 < 2500, "nothing runs: no waiting")
    vim.fn.delete(at("a"), "rf")
    empty_bin()

    -- ── a folder and a symlink ──────────────────────────────────────────────
    put("c/dir/in", ("x"):rep(600))
    put("c/big/a/in", ("x"):rep(600))
    put("c/big/b", ("x"):rep(600))
    local links = uv.fs_symlink(at("c/big"), at("c/link")) ~= nil
    local items = links and { "c/dir", "c/link" } or { "c/dir" }
    if not links then
      H.skipped("recycle_bin: a symlink", "none can be made here")
    end
    local stays = vim.tbl_map(function()
      return "unsure"
    end, items)
    has_bin = false
    same(fates(items), stays, "the drive has no bin: they stay")
    eq(#scripts, 1, "... with one program")
    drive = nil
    same(fates(items), stays, "nobody knows the drive: they stay")
    eq(#scripts, 0, "... without a program")
    drive, has_bin = "C", true
    same(fates({ "c/big", "c/dir" }), { "unsure", "trashed" }, "a folder larger than the bin stays")
    eq(cat("c/big/a/in"), ("x"):rep(600), "... whole")
    if links then
      same(fates({ "c/link" }), { "trashed" }, "a link to it is small")
      eq(cat("c/big/a/in"), ("x"):rep(600), "... and goes without what it points to")
    end
    drive = nil
    same(fates({ "c/big" }, { unchecked = true }), { "trashed" }, "agreed to: sent as it is")
    eq(#scripts, 1, "... with the program")
    drive = "C"

    uv.fs_link = function()
      return nil, "ENOTSUP"
    end
    put("c/lost", "L")
    has_bin = false
    same(fates({ "c/lost" }), { "unsure" }, "no hard links: a file is no safer than a folder")
    has_bin = true
    put("c/huge", ("x"):rep(1200))
    same(fates({ "c/huge" }), { "unsure" }, "... nor one larger than the bin")
    uv.fs_link = real.link

    -- ── several ─────────────────────────────────────────────────────────────
    empty_bin()
    put("b/kept", "K")
    put("b/lost", "L")
    put("b/dir/in", "IN")
    put("b/dir/deep/in", "IN")
    same(
      fates({ "b/dir/deep/in", "b/lost", "b/kept", "b/none", "b/dir", "b/dir/in", "b/kept" }),
      { "trashed", "put back", "trashed", "failed", "trashed", "trashed", "trashed" },
      "several: only what has no bin comes back"
    )
    eq(#scripts, 1, "... one program for all")
    eq(select(2, scripts[1]:gsub("@{Path=", "")), 3, "... each is sent once, with what is in it")
    same(ls("b"), { "lost" }, "... nothing else is left there")
    same(ls("bin/dir"), { "deep", "in" }, "... no second link went along")
    empty_bin()
    put("b/one", "1")
    assert(uv.fs_link(at("b/one"), at("b/two")))
    same(fates({ "b/one", "b/two" }), { "trashed", "trashed" }, "two links of one file")
    put("b/lost1", "1")
    assert(uv.fs_link(at("b/lost1"), at("b/lost2")))
    same(fates({ "b/lost1", "b/lost2" }), { "put back", "put back" }, "... and both lost")
    vim.fn.delete(at("b"), "rf")

    empty_bin()
    -- the bin takes 1000: what goes together must fit together, or the last pushes out the first
    for name, size in pairs({
      ["k/one"] = 600,
      ["k/two/in"] = 300,
      ["k/three"] = 300,
      ["k/four/in"] = 50,
    }) do
      put(name, ("x"):rep(size))
    end
    local four = { "k/one", "k/two", "k/three", "k/four" }
    same(fates(four), { "trashed", "trashed", "full", "trashed" }, "together larger than the bin")
    eq(#scripts, 1, "... one program for all")
    same(ls("k"), { "three" }, "... no second link is left beside it")
    same(fates({ "k/three" }), { "trashed" }, "... alone it fits")
    put("k/one", ("x"):rep(600))
    put("k/two/in", ("x"):rep(600))
    r = send({ "k/one", "k/two" })[2]
    eq(r.no_trash, "full", "a folder after a file")
    ok(r.err:find("too small for all", 1, true), "... the reason")
    empty_bin()
    has_bin = false
    put("k/one", "1")
    put("k/three", "3")
    same(fates({ "k/one", "k/three" }), { "put back", "put back" }, "no bin at all: files are held")
    has_bin = true
    vim.fn.delete(at("k"), "rf")
    empty_bin()

    put("b/one", "1")
    put("b/lost", "L")
    local list
    trash.trash_many({ at("b/one"), at("b/lost") }, function(results)
      list = results
    end)
    vim.wait(5000, function()
      return list ~= nil
    end, 5)
    eq(list[1].ok, true, "trash_many: with a bin")
    eq(list[2].no_trash, "put back", "trash_many: without")
    empty_bin()

    local many = {}
    for i = 1, 400 do
      many[i] = ("m/%s%d"):format(("n"):rep(60), i)
      put(many[i], "xx")
    end
    local all = fates(many)
    ok(#scripts > 1, "a line too long for Windows: more than one program")
    for _, script in ipairs(scripts) do
      ok(#script < 32000, "... each one is short enough: " .. #script)
    end
    eq(
      scripts[2]:find("$used = @{C=[int64]", 1, true),
      1,
      "... it knows what the one before it sent"
    )
    eq(#vim.tbl_filter(function(fate)
      return fate == "trashed"
    end, all), 400, "... all are sent")
    empty_bin()
    for i = 1, 400 do
      put(many[i], "xxx")
    end
    all = fates(many)
    eq(#vim.tbl_filter(function(fate)
      return fate == "full"
    end, all), 67, "... 333 of three bytes fit into 1000")
    vim.fn.delete(at("m"), "rf")
    empty_bin()
    same(fates({}), {}, "nothing at all")

    -- ── a second run while the program is at it ─────────────────────────────
    put("a/x", "X")
    put("a/dir/in", "IN")
    empty_bin()
    local go, first
    wait_for = function(done)
      go = done
    end
    bin.send({ at("a/x"), at("a/dir") }, function(results)
      first = results
    end)
    wait_for = nil
    eq(first, nil, "the program is at it")
    put("a/x", "X") -- the stand-in has moved it already
    local again = { "a/x", "a/X", "a", "a/dir/in", "a/dir" }
    for _, name in ipairs(again) do
      eq(bin.in_hand(at(name)), true, "in hand: " .. name)
    end
    eq(bin.in_hand(at("a/xy")), false, "in hand: not a name that begins like it")
    put("a/dir/in", "IN")
    scripts = {}
    ok(send({ "a/dir/in" })[1].err:find("already", 1, true), "a second run is refused")
    eq(#scripts, 0, "... no program is started")
    go()
    vim.wait(5000, function()
      return first ~= nil
    end, 5)
    eq(bin.in_hand(at("a/x")), false, "done: no longer in hand")
    vim.fn.delete(at("a"), "rf")

    -- ── WSL ─────────────────────────────────────────────────────────────────
    system = "wsl"
    eq(real_handles("/mnt/c/x"), true, "WSL: a Windows drive")
    eq(real_handles("/home/x"), false, "WSL: the Linux file system")
    eq(real_handles("/mnt/data/x"), false, "WSL: another mount")
    same(fates({ "a/x" }), { "failed" }, "WSL: not on a Windows drive")
    bin.handles = function()
      return true
    end
    put("d/x", "X")
    put("d/dir/in", "IN")
    empty_bin()
    same(fates({ "d/x", "d/dir" }), { "trashed", "trashed" }, "WSL: with a bin")
    ok(scripts[1]:find("Drive='C'", 1, true), "WSL: a file is only sent with the check for a bin")
    has_bin = false
    put("d/x", "X")
    same(fates({ "d/x" }), { "unsure" }, "WSL: without one")
    same(ls("d"), { "x" }, "WSL: no link is left beside it")
    -- a count of links that is an old one
    has_bin = true
    for _, case in ipairs({
      { "the program failed, the count says kept", false, false },
      { "the program says ok, the file is seen there", true, true },
      { "the program failed, the file is seen there", false, true },
    }) do
      put("g/lost", "L")
      local stat = real.lstat(at("g/lost"))
      claims = case[2]
      meanwhile = function()
        meanwhile = nil
        uv.fs_lstat = function(path)
          local now = real.lstat(path)
          if path == at("g/lost") then
            return case[3] and stat or now
          end
          if now and path:find("lost.keep-", 1, true) then
            now.nlink = 2
          end
          return now
        end
      end
      local unclear = send({ "g/lost" })[1]
      uv.fs_lstat, claims = real.lstat, true
      eq(unclear.ok, false, case[1])
      eq(vim.fn.readfile(unclear.path)[1], "L", case[1] .. ": the link is kept")
      vim.fn.delete(at("g"), "rf")
    end
    bin.handles = real_handles

    -- ── which drive it is ───────────────────────────────────────────────────
    local devs = { ["C:/"] = 1, ["C:\\p"] = 1, ["C:\\usb"] = 2, ["/mnt/c"] = 1, ["/mnt/c/p"] = 1 }
    local where = {
      ["C:/p"] = "C:\\p",
      ["C:/usb"] = "C:\\usb",
      ["Z:/"] = "\\\\server\\share",
      ["/mnt/c/p"] = "/mnt/c/p",
      ["/mnt/c/home"] = "/home/x",
    }
    uv.fs_realpath = function(path)
      return where[path]
    end
    uv.fs_stat = function(path)
      return devs[path] and { dev = devs[path] }
    end
    system = "windows"
    eq(real_drive_of("C:\\p\\x"), "C", "a local drive")
    eq(real_drive_of("C:/usb/x"), nil, "a volume mounted below it")
    eq(real_drive_of("Z:/x"), nil, "a network drive with a letter")
    eq(real_drive_of("C:/none/x"), nil, "a folder that is not there")
    eq(real_counts("Z:/x"), false, "the count of links: not believed on a network drive")
    eq(real_counts("C:/p/x"), true, "... on a local one it is")
    system = "wsl"
    eq(real_drive_of("/mnt/c/p/x"), "C", "WSL: a Windows drive")
    eq(real_drive_of("/mnt/c/home/x"), nil, "WSL: a link out of it")
    eq(real_counts("/mnt/c/p/x"), false, "... not in WSL")
    uv.fs_realpath, uv.fs_stat = real.realpath, real.stat

    -- ── the script: held to "in doubt, no" ──────────────────────────────────
    system = "windows"
    local text = bin._scripts({
      { path = "C:\\it’s", is_dir = true, bin = { letter = "C", size = 0, folder = true } },
    })[1].text
    ok(text:find("'C:\\it’’s'", 1, true), "a quote in a name")
    eq(text:find('"', 1, true), nil, "no double quote")
    eq(text:find("SilentlyContinue", 1, true), nil, "no error is passed over")
    for name, last in pairs({
      ["Get%-Bin"] = "return $max } catch { return 0 } }; ",
      ["Get%-Size"] = "return $sum } catch { return -2 } }; ",
    }) do
      local body = text:match("function " .. name .. "%b().-catch.-}.-}; ")
      ok(body and vim.endswith(body, last), name .. ": every failure in it is a no")
    end
    ok(text:find("$LASTEXITCODE -ne 0 -or $volume -notmatch", 1, true), "a volume without a name")
    ok(text:find("$room = $bins[$d] - $used[$d];", 1, true), "what this run has sent is taken off")
    ok(text:find("if ($d) { $used[$d] += $n };", 1, true), "... and counted once it is sent")
    ok(text:find("-or -not $e.LinkType", 1, true), "a linked folder is not followed")
    ok(
      text:find("$t.Path.Length + $t.Long -ge 260", 1, true),
      "a folder with a path that is too long for the bin"
    )
    ok(text:find("if ($sum -ge $room) { return -1 }", 1, true), "it stops at the limit")

    -- ── trash_many elsewhere, what lies at a place ──────────────────────────
    system = "linux"
    vim.fn.executable = function()
      return 0
    end
    put("h/a", "A")
    put("h/b", "B")
    H.with_patched(vim.env, "XDG_DATA_HOME", at("xdg"), function()
      local got
      trash.trash_many({ at("h/a"), at("h/none"), at("h/b") }, function(results)
        got = results
      end)
      vim.wait(5000, function()
        return got ~= nil
      end, 5)
      same(
        vim.tbl_map(function(res)
          return res.ok
        end, got),
        { true, false, true },
        "trash_many: one that fails does not stop the rest"
      )
      same(ls("xdg/Trash/files"), { "a", "b" }, "trash_many: both are in the trash")
    end)

    put("i/x", "X")
    local id = trash.identity(at("i/x"))
    eq(trash.is_same(at("i/x"), id), true, "identity: the same file")
    put("i/y", "X")
    assert(uv.fs_rename(at("i/y"), at("i/x")))
    eq(trash.is_same(at("i/x"), id), false, "identity: another file")
    id = trash.identity(at("i/x"))
    assert(uv.fs_utime(at("i/x"), 1000, 1000))
    eq(trash.is_same(at("i/x"), id), false, "identity: written to")
    id = trash.identity(at("i"))
    put("i/z", "")
    assert(uv.fs_utime(at("i"), 1000, 1000))
    -- where the number does not name the folder (rounded, Windows) nothing about it may have changed
    eq(
      trash.is_same(at("i"), id),
      id.ino ~= 0 and math.abs(id.ino) < 2 ^ 53,
      "identity: a folder with something new in it"
    )
    eq(trash.identity(at("none")), nil, "identity: nothing there")
    -- Windows rounds file numbers: another folder at the same place can show the same one
    do
      put("k/dir/in", "IN")
      local born = 1
      H.with_patched(uv, "fs_lstat", function(path)
        local st = real.lstat(path)
        if st and st.type == "directory" then
          st.ino, st.birthtime = 2 ^ 53 + 8, { sec = born, nsec = 0 }
        end
        return st
      end, function()
        local seen = trash.identity(at("k/dir"))
        eq(trash.is_same(at("k/dir"), seen), true, "identity: the same rounded folder")
        born = 61
        eq(trash.is_same(at("k/dir"), seen), false, "identity: another folder with the same number")
      end)
    end
    -- the trash program deleted a held file, and something new with a number that looks the same took its place
    do
      empty_bin()
      put("l/x", "OLD")
      local held = bin.hold({ at("l/x") })
      ok(held[1] ~= nil, "settle: the file is held")
      held[1].sure = true -- the volume counts its links, so nothing is opened to make sure
      assert(uv.fs_unlink(at("l/x")))
      put("l/x", "NEW")
      local out
      H.with_patched(uv, "fs_lstat", function(path)
        local st = real.lstat(path)
        if st and path == at("l/x") then
          st.ino, st.dev = held[1].ino, held[1].dev
        end
        return st
      end, function()
        out = bin.settle(held, { { ok = true } })
      end)
      eq(out[1].ok, false, "settle: reported")
      eq(cat("l/x"), "NEW", "settle: the new file stays")
      eq(vim.fn.readfile(out[1].path)[1], "OLD", "settle: the old one is kept under the other name")
    end
    eq(trash.is_same(at("none"), nil), false, "identity: nothing is not the same as nothing")

    -- ── after a yes ─────────────────────────────────────────────────────────
    empty_bin()
    system = "windows"
    local function yes(name, no_trash, seen)
      local got
      scripts = {}
      trash.for_good(at(name), no_trash, seen or trash.identity(at(name)), function(res)
        got = res
      end)
      eq(got, nil, "for_good: never before the call has returned")
      vim.wait(5000, function()
        return got ~= nil
      end, 5)
      return got
    end
    for _, why in ipairs({ "put back", "unsure", "full" }) do
      put("j/x", "X")
      eq(yes("j/x", why).ok, true, "for_good: a file, " .. why)
      eq(uv.fs_lstat(at("j/x")), nil, "for_good: gone")
      eq(#scripts, 0, "for_good: a file needs no program")
    end
    put("j/dir/in", "IN")
    eq(yes("j/dir", "unsure").ok, true, "for_good: a folder")
    eq(cat("bin/dir/in"), "IN", "for_good: there was a bin after all")
    empty_bin()
    put("j/dir/in", ("x"):rep(2000))
    eq(yes("j/dir", "full").ok, true, "for_good: a folder there is no room for")
    same({ ls("j"), ls("bin") }, { {}, {} }, "for_good: gone, nothing is pushed out of the bin")
    put("j/x", "X")
    local before = trash.identity(at("j/x"))
    assert(uv.fs_unlink(at("j/x")))
    put("j/x/in", "IN")
    local refused = yes("j/x", "put back", before)
    eq(refused.ok, false, "for_good: something else lies there")
    ok(refused.err:find("not what the question was about", 1, true), "for_good: the reason")
    eq(cat("j/x/in"), "IN", "for_good: whole")
    eq(yes("j/none", "unsure").ok, false, "for_good: nothing there")
  end)

  run_argv.run_blocking_result, run_argv.run_async_captured = real.blocking, real.async
  uv.fs_link, uv.fs_lstat, uv.fs_stat, uv.fs_realpath =
    real.link, real.lstat, real.stat, real.realpath
  vim.fn.executable = real.executable
  for name, value in pairs(saved) do
    package.loaded[name] = value
  end

  -- ── Windows: the real PowerShell; an item for which there is no bin stays ───
  if passed and saved["lib.nvim.cross.platform.is_windows"]() then
    passed, err = pcall(function()
      put("w/dir/in", ("x"):rep(600))
      local function look(code)
        local text = bin._scripts({
          { path = "C:\\x", is_dir = true, bin = { letter = "C", size = 0, folder = true } },
        })[1].text
        local functions = assert(text:match("^(.-)%$targets = "))
        local res = real.blocking({
          "powershell",
          "-NoProfile",
          "-NonInteractive",
          "-Command",
          functions .. code,
        })
        return vim.trim(res.stdout .. (res.stderr or ""))
      end
      local dir = at("w/dir"):gsub("/", "\\")
      ok(look("Get-Bin 'C'"):find("^%d+$"), "Windows: the bin of C has a size or there is none")
      -- A letter this machine has no drive on. Windows is asked: a network or an empty drive is one too.
      local taken = " "
        .. look("[IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name[0] }"):upper()
      local free
      for byte = ("Z"):byte(), ("D"):byte(), -1 do
        if not taken:find("%s" .. string.char(byte)) then
          free = string.char(byte)
          break
        end
      end
      if free then
        eq(
          look(("Get-Bin '%s'"):format(free)),
          "0",
          "Windows: a drive that is not there has no bin"
        )
      end
      eq(look(("Get-Size '%s' 601"):format(dir)), "600", "Windows: a folder that fits")
      eq(look(("Get-Size '%s' 600"):format(dir)), "-1", "Windows: one that does not")
      eq(look(("Get-Size '%s-none' 600"):format(dir)), "-2", "Windows: one that is not there")
      local script, res, list
      -- only with a drive that is not there: with one that is, the folder would go to its real bin
      if free then
        script = bin._scripts({
          { path = dir, is_dir = true, bin = { letter = free, size = 0, folder = true } },
        })[1].text
        res = real.blocking({ "powershell", "-NoProfile", "-NonInteractive", "-Command", script })
        list = vim.json.decode(res.stdout)
        eq(list[1].NoBin, true, "Windows: no bin, not sent: " .. res.stdout .. tostring(res.stderr))
        ok(uv.fs_stat(at("w/dir/in")), "Windows: it is still there")
      else
        print("n/a  every drive letter from D to Z is taken: no drive without a bin to ask about")
      end
      -- a file with a path of 260 characters: Windows would delete the folder for good
      local long = 260 - #at("w/dir/in")
      eq(look(("Get-Size '%s' 601 %d"):format(dir, long - 1)), "600", "Windows: a path of 259")
      eq(look(("Get-Size '%s' 601 %d"):format(dir, long)), "-2", "Windows: a path of 260")

      -- a bin of 700 bytes; `gone`, so that nothing goes to the real one
      local three = {}
      for i, size in ipairs({ 600, 600, 50 }) do
        put("w/" .. i .. "/in", ("x"):rep(size))
        three[i] = {
          path = at("w/" .. i):gsub("/", "\\"),
          is_dir = true,
          bin = { letter = "C", size = 0, folder = true },
          gone = true,
        }
      end
      -- after something was sent: nobody can tell of these, that is not "does not fit"
      three[4] = vim.tbl_extend("force", three[3], { path = at("w/none"):gsub("/", "\\") })
      put("w/5/in", "x")
      three[5] = vim.tbl_extend("force", three[3], { path = at("w/5"):gsub("/", "\\") })
      three[5].bin = { letter = "C", size = 0, folder = true, long = 260 - #at("w/5/in") }
      script = bin
        ._scripts(three)[1].text
        :gsub("%$targets = ", "function Get-Bin($l) { return 700 }; %0", 1)
      res = real.blocking({ "powershell", "-NoProfile", "-NonInteractive", "-Command", script })
      list = vim.json.decode(res.stdout)
      eq(list[1].Ok, true, "Windows: the first fits: " .. res.stdout .. tostring(res.stderr))
      same({ list[2].NoBin, list[2].Full }, { true, true }, "Windows: the second does not")
      eq(list[3].Ok, true, "Windows: a small one after it does")
      same({ list[4].NoBin, list[4].Full }, { true, false }, "Windows: one that cannot be read")
      same({ list[5].NoBin, list[5].Full }, { true, false }, "Windows: one with too long a path")
      same(ls("w"), { "2", "5", "dir" }, "Windows: only those are left")
    end)
  end
  vim.fn.delete(root, "rf")
  if not passed then
    error(err, 0)
  end
end
