-- TESTS/fs_quarantine_spec.lua -- lib.nvim.fs.quarantine: numbered backups of a broken file that never overwrite.

return function(H)
  local eq, ok = H.eq, H.ok
  local quarantine = require("lib.nvim.fs.quarantine")
  local uv = vim.uv or vim.loop

  local function write(path, bytes)
    local f = assert(io.open(path, "wb"))
    f:write(bytes)
    f:close()
  end

  local function read(path)
    local f = io.open(path, "rb")
    if not f then
      return nil
    end
    local bytes = f:read("*a")
    f:close()
    return bytes
  end

  -- Every path below lies in this spec's own temp folder.
  local root = vim.fn.tempname()
  local function folder(name)
    local dir = root .. "/" .. name
    vim.fn.mkdir(dir, "p")
    return dir
  end

  local function count(dir)
    local n, handle = 0, uv.fs_scandir(dir)
    while handle and uv.fs_scandir_next(handle) do
      n = n + 1
    end
    return n
  end

  -- ── numbered, byte for byte, the original untouched ──
  local dir = folder("basic")
  local path = dir .. "/state.json"
  local first, second = "{one\r\n\026\000", "{two"
  write(path, first)

  local backup, saved, err = quarantine(path, first)
  eq(backup, path .. ".corrupt", "the first backup name")
  eq(saved, true, "the first backup is made: " .. tostring(err))
  eq(err, nil)
  eq(read(backup), first, "bytes as given")
  eq(read(path), first, "the original stays")

  backup, saved = quarantine(path, second)
  eq(backup, path .. ".corrupt.2", "other data gets the next number")
  eq(saved, true)
  eq(read(path .. ".corrupt"), first, "the older backup is untouched")
  eq(read(backup), second)

  -- ── the same bytes again: no further copy ──
  backup, saved = quarantine(path, second)
  eq(backup, path .. ".corrupt.2", "the backup that already holds the bytes is named")
  eq(saved, true)
  backup = quarantine(path, first)
  eq(backup, path .. ".corrupt", "the older one is found as well")
  eq(count(dir), 3, "the original and two backups, nothing else")

  -- same size, other bytes: not the same data
  backup = quarantine(path, "{owt")
  eq(backup, path .. ".corrupt.3", "equal length is not equal content")
  eq(read(path .. ".corrupt.2"), second)

  -- a backup of another size is not opened: a broken file may be loaded over and over
  local sized_path = folder("sizes") .. "/s.json"
  write(sized_path .. ".corrupt", "ab")
  write(sized_path .. ".corrupt.2", "abcdef")
  local opened = {}
  local open_for_real = uv.fs_open
  H.with_patched(uv, "fs_open", function(p, ...)
    opened[#opened + 1] = p
    return open_for_real(p, ...)
  end, function()
    backup = quarantine(sized_path, "abcdef")
  end)
  eq(backup, sized_path .. ".corrupt.2", "found by size and bytes")
  eq(#opened, 1, "only the backup of the same size is read")

  -- ── a rival takes the name between the check and the exclusive open ──
  ---@param rival_bytes string
  ---@param mine string
  ---@param name string
  local function race(rival_bytes, mine, name)
    local race_path = folder(name) .. "/s.json"
    local real_open, raced = uv.fs_open, false
    local got, got_ok
    H.with_patched(uv, "fs_open", function(p, flags, ...)
      if not raced and flags == "wx" then
        raced = true
        write(p, rival_bytes)
      end
      return real_open(p, flags, ...)
    end, function()
      got, got_ok = quarantine(race_path, mine)
    end)
    ok(raced, "the rival ran")
    eq(got_ok, true)
    eq(read(race_path .. ".corrupt"), rival_bytes, "the rival's backup is not overwritten")
    return race_path, got
  end

  local race_path, got = race("rival", "mine!", "race_other")
  eq(got, race_path .. ".corrupt.2", "other data than the rival's: the next name")
  eq(read(got), "mine!")
  race_path, got = race("same", "same", "race_same")
  eq(got, race_path .. ".corrupt", "the rival saved these very bytes: its file is the answer")

  -- ── a folder on a backup name is skipped, not written into ──
  path = folder("dir_squat") .. "/s.json"
  vim.fn.mkdir(path .. ".corrupt", "p")
  backup, saved = quarantine(path, "x")
  eq(backup, path .. ".corrupt.2", "the folder is skipped")
  eq(saved, true)
  eq(count(path .. ".corrupt"), 0, "nothing inside the folder")

  -- ── a link on a backup name is neither written through nor taken for a backup ──
  dir = folder("link_squat")
  path = dir .. "/s.json"
  local target = dir .. "/target"
  local dangling_made = uv.fs_symlink(dir .. "/nowhere", path .. ".corrupt")
  if dangling_made then
    write(target, "x")
    assert(uv.fs_symlink(target, path .. ".corrupt.2"))
    backup, saved = quarantine(path, "x")
    eq(backup, path .. ".corrupt.3", "both links are skipped, even the one with the same bytes")
    eq(saved, true)
    eq(uv.fs_lstat(dir .. "/nowhere"), nil, "the dangling link is not written through")
    eq(read(target), "x")
  else
    H.skipped("quarantine: links on a backup name", "no symlink right on this host")
  end

  -- the same without a symlink right: a name that `lstat` calls a link never counts as a backup
  path = folder("link_stub") .. "/s.json"
  write(path .. ".corrupt", "x")
  local real_lstat = uv.fs_lstat
  H.with_patched(uv, "fs_lstat", function(p)
    local stat = real_lstat(p)
    if stat and p == path .. ".corrupt" then
      stat.type = "link"
    end
    return stat
  end, function()
    backup, saved = quarantine(path, "x")
  end)
  eq(backup, path .. ".corrupt.2", "a link with the same bytes is skipped")
  eq(saved, true)

  -- ── the cap: a failure, nothing deleted or overwritten ──
  dir = folder("cap")
  path = dir .. "/s.json"
  local opts = { max_copies = 2 }
  quarantine(path, "a", opts)
  quarantine(path, "b", opts)
  backup, saved, err = quarantine(path, "c", opts)
  eq(backup, nil, "cap: no path, nothing was written")
  eq(saved, false, "cap: reported as a failure")
  ok(type(err) == "string" and err:find("2 backup names", 1, true) ~= nil, tostring(err))
  eq(read(path .. ".corrupt"), "a")
  eq(read(path .. ".corrupt.2"), "b")
  eq(count(dir), 2, "cap: no third file")
  backup, saved = quarantine(path, "b", opts)
  eq(saved, true, "cap: bytes already kept still count as kept")
  eq(backup, path .. ".corrupt.2")

  -- the default cap
  dir = folder("cap_default")
  path = dir .. "/s.json"
  for i = 1, 100 do
    write(path .. ".corrupt" .. (i > 1 and ("." .. i) or ""), "old" .. i)
  end
  backup, saved = quarantine(path, "new")
  eq(saved, false, "cap: 100 by default")
  eq(count(dir), 100)

  -- ── a failed or short write leaves no half backup and says so ──
  dir = folder("write_fail")
  path = dir .. "/s.json"
  write(path, "original")
  for name, stub in pairs({
    failed = function()
      return nil, "ENOSPC: no space left on device"
    end,
    short = function()
      return 1
    end,
  }) do
    H.with_patched(uv, "fs_write", stub, function()
      backup, saved, err = quarantine(path, "original")
    end)
    eq(saved, false, name .. " write: failure")
    eq(backup, path .. ".corrupt", name .. " write: the name that could not be written")
    ok(type(err) == "string" and err:find("write failed", 1, true) ~= nil, tostring(err))
    eq(count(dir), 1, name .. " write: no half backup")
    eq(read(path), "original", name .. " write: the original stays")
  end

  -- ── the backup is flushed to the disk before it counts ──
  for code, expected in pairs({ ENOSPC = false, ENOTSUP = true }) do
    local sync_path = folder("sync_" .. code) .. "/s.json"
    local flushes = 0
    H.with_patched(uv, "fs_fsync", function()
      flushes = flushes + 1
      return nil, code .. ": stubbed", code
    end, function()
      backup, saved, err = quarantine(sync_path, "x")
    end)
    eq(flushes, 1, code .. ": flushed once")
    eq(saved, expected, code .. ": lost bytes fail, a file system that cannot flush does not")
    eq(uv.fs_lstat(sync_path .. ".corrupt") ~= nil, expected, code .. ": no backup of lost bytes")
  end

  -- ── a backup is no more open than the original ──
  -- (the mode is stubbed and read off the exclusive open: Windows has no such bits to look at afterwards)
  local function mode_of_backup(original_mode)
    local mode_path = folder("mode_" .. tostring(original_mode)) .. "/s.json"
    local real_stat, real_open, asked = uv.fs_stat, uv.fs_open, nil
    H.with_patched(uv, "fs_stat", function(p)
      if p == mode_path then
        return original_mode and { type = "file", mode = original_mode } or nil
      end
      return real_stat(p)
    end, function()
      H.with_patched(uv, "fs_open", function(p, flags, mode, ...)
        if flags == "wx" then
          asked = mode
        end
        return real_open(p, flags, mode, ...)
      end, function()
        backup, saved = quarantine(mode_path, "x")
      end)
    end)
    eq(saved, true, "mode: saved")
    return asked
  end
  eq(mode_of_backup(33152), 384, "a 0600 original: 0600")
  eq(mode_of_backup(33184), 416, "a 0640 original: 0640")
  eq(mode_of_backup(33060), 420, "a read-only 0444 original: 0644, the owner can still write")
  eq(mode_of_backup(33261), 420, "a 0755 original: no execute bit")
  eq(mode_of_backup(nil), 420, "no original: 0644")

  -- ── bad arguments are answered, nothing is made ──
  dir = folder("bad_args")
  path = dir .. "/s.json"
  for name, args in pairs({
    ["no path"] = { nil, "x" },
    ["no content"] = { path, nil },
    ["empty path"] = { "", "x" },
    ["a folder path"] = { dir .. "/", "x" },
    ["a backslash folder path"] = { dir .. "\\", "x" },
    ["a NUL in the path"] = { dir .. "/a\000b", "x" },
    ["opts not a table"] = { path, "x", 3 },
    ["max_copies 0"] = { path, "x", { max_copies = 0 } },
    ["max_copies inf"] = { path, "x", { max_copies = math.huge } },
    ["max_copies text"] = { path, "x", { max_copies = "3" } },
  }) do
    backup, saved, err = quarantine(args[1], args[2], args[3])
    eq(backup, nil, name)
    eq(saved, false, name)
    ok(type(err) == "string", name .. ": a reason")
  end
  eq(count(dir), 0, "bad arguments: nothing was made")

  -- ── cache.disk goes through the module and reports a full set of backups ──
  local disk = require("lib.nvim.cache.disk")
  dir = folder("disk")
  path = dir .. "/ns.json"
  write(path, "{broken")
  for i = 1, 100 do
    write(path .. ".corrupt" .. (i > 1 and ("." .. i) or ""), "old" .. i)
  end
  local data, load_err = disk.load("ns", { dir = dir })
  eq(data, nil)
  eq(
    load_err,
    "invalid json: backup to " .. path .. ".corrupt* failed, original left in place at " .. path
  )
  eq(read(path), "{broken", "cache.disk: the original stays")

  -- a caller that does not look at that error and saves must not destroy the only copy
  local stored, store_err = disk.save("ns", { fresh = true }, { dir = dir })
  eq(stored, false, "cache.disk: save refuses a file it could not back up")
  ok(tostring(store_err):find("refusing to overwrite", 1, true) ~= nil, tostring(store_err))
  eq(read(path), "{broken", "cache.disk: still the original")

  -- a name is free again: the backup is made first, then the save goes through
  assert(os.remove(path .. ".corrupt.7"))
  eq(disk.save("ns", { fresh = true }, { dir = dir }), true, "cache.disk: saved once backed up")
  eq(read(path .. ".corrupt.7"), "{broken", "cache.disk: the broken bytes are kept")
  ok(vim.deep_equal(disk.load("ns", { dir = dir }), { fresh = true }), "cache.disk: the new data")

  -- `clear` is a wish to drop the file: nothing is left to protect
  write(path, "{again")
  eq(disk.load("ns", { dir = dir }), nil)
  eq(disk.save("ns", {}, { dir = dir }), false, "cache.disk: refused again")
  eq(disk.clear("ns", { dir = dir }), true)
  eq(disk.save("ns", {}, { dir = dir }), true, "cache.disk: saved after clear")

  -- a consumer: frecency overwrites a file it reads as invalid, but not one without a backup
  dir = folder("disk_frecency")
  path = dir .. "/ns.json"
  write(path, "{broken")
  for i = 1, 100 do
    write(path .. ".corrupt" .. (i > 1 and ("." .. i) or ""), "old" .. i)
  end
  local store = require("lib.nvim.frecency").store({
    namespace = "ns",
    dir = dir,
    autoflush = false,
  })
  local flushed
  H.with_patched(vim, "notify", function() end, function()
    store:record("k")
    flushed = store:flush()
  end)
  eq(flushed, false, "frecency: flush is refused")
  eq(read(path), "{broken", "frecency: the original stays")

  vim.fn.delete(root, "rf")
end
