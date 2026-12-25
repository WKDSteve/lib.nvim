-- TESTS/fs_may_replace_spec.lua -- lib.nvim.fs.may_replace: no whenever replacing the file could lose data.

return function(H)
  local eq, ok = H.eq, H.ok
  local may_replace = require("lib.nvim.fs.may_replace")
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
  vim.fn.mkdir(root, "p")

  local seen
  local function decodes(raw)
    seen = raw
    return raw:sub(1, 1) == "{" and raw:sub(-1) == "}"
  end

  local function refused(path, what, decoder)
    local safe, backup, err = may_replace(path, decoder or decodes)
    eq(safe, false, what .. ": no")
    eq(backup, nil, what .. ": no backup")
    ok(type(err) == "string", what .. ": a reason")
    return err
  end

  -- ── nothing to lose ──
  local path = root .. "/missing.json"
  local safe, backup, err = may_replace(path, decodes)
  eq(safe, true, "missing: yes")
  eq(backup, nil)
  eq(err, nil)

  path = root .. "/empty.json"
  write(path, "")
  seen = nil
  safe, backup = may_replace(path, decodes)
  eq(safe, true, "empty: yes")
  eq(backup, nil)
  eq(seen, nil, "empty: nothing to decode")

  -- ── a good file: yes, no copy ──
  path = root .. "/good.json"
  write(path, "{a\r\n}")
  safe, backup = may_replace(path, decodes)
  eq(safe, true, "good: yes")
  eq(backup, nil)
  eq(seen, "{a\r\n}", "the bytes as stored")
  eq(uv.fs_lstat(path .. ".corrupt"), nil, "good: no copy")

  -- ── a damaged file: copied first ──
  path = root .. "/damaged.json"
  write(path, "{half")
  safe, backup, err = may_replace(path, decodes)
  eq(safe, true, "damaged: yes, once the copy is there")
  eq(backup, path .. ".corrupt")
  eq(err, nil)
  eq(read(backup), "{half")
  eq(read(path), "{half", "the original stays")

  -- ── a BOM is handed to decodes: it mirrors the reader ──
  path = root .. "/bom.json"
  write(path, "\239\187\191{}")
  safe, backup = may_replace(path, decodes)
  eq(safe, true, "BOM: yes, once copied")
  eq(seen, "\239\187\191{}", "BOM: not stripped")
  eq(backup, path .. ".corrupt", "a reader that does not take the BOM: copied")
  safe, backup = may_replace(path, function(raw)
    return decodes((raw:gsub("^\239\187\191", "")))
  end)
  eq(safe, true, "BOM: a decoder that strips it")
  eq(backup, nil, "BOM: no copy then")

  -- ── only `true` counts as decoded ──
  path = root .. "/truthy.json"
  write(path, "{}")
  safe, backup = may_replace(path, function()
    return {}
  end)
  eq(safe, true)
  eq(backup, path .. ".corrupt", "a truthy answer that is not true: copied")

  -- ── a decoder that raises ──
  path = root .. "/raises.json"
  write(path, "{}")
  err = refused(path, "decodes raises", function()
    error("boom")
  end)
  ok(err:find("boom", 1, true) ~= nil, err)
  eq(uv.fs_lstat(path .. ".corrupt"), nil)

  -- ── a folder instead of the file ──
  path = root .. "/folder.json"
  vim.fn.mkdir(path, "p")
  err = refused(path, "folder")
  ok(err:find("not a file", 1, true) ~= nil, err)

  -- ── the lookup fails for another reason than "not there" ──
  path = root .. "/denied.json"
  H.with_patched(uv, "fs_stat", function()
    return nil, "EPERM: stubbed", "EPERM"
  end, function()
    refused(path, "stat error")
  end)

  -- ── a link that leads nowhere (stubbed: no symlink right needed) ──
  H.with_patched(uv, "fs_lstat", function()
    return { type = "link" }
  end, function()
    err = refused(root .. "/dangling.json", "dangling link")
    ok(err:find("leads nowhere", 1, true) ~= nil, err)
  end)
  H.with_patched(uv, "fs_lstat", function()
    return nil, "EACCES: stubbed", "EACCES"
  end, function()
    refused(root .. "/nolstat.json", "lstat error")
  end)

  -- ── locked or unreadable ──
  path = root .. "/locked.json"
  write(path, "{}")
  H.with_patched(io, "open", function()
    return nil, path .. ": Permission denied"
  end, function()
    err = refused(path, "open fails")
  end)
  ok(err:find("Permission denied", 1, true) ~= nil, err)

  ---@param reader fun(): string|nil, string|nil
  ---@param what string
  local function bad_read(reader, what)
    local closed = false
    H.with_patched(io, "open", function()
      return {
        read = reader,
        close = function()
          closed = true
        end,
      }
    end, function()
      refused(path, what)
    end)
    eq(closed, true, what .. ": closed")
  end
  bad_read(function()
    return nil, "Permission denied"
  end, "read fails")
  bad_read(function()
    error("read raised")
  end, "read raises")
  bad_read(function()
    return ""
  end, "short read: empty")
  bad_read(function()
    return "{"
  end, "short read: part")
  eq(read(path), "{}", "unreadable: untouched")

  -- ── the copy cannot be made ──
  path = root .. "/nocopy.json"
  write(path, "{half")
  H.with_patched(uv, "fs_write", function()
    return nil, "ENOSPC: stubbed"
  end, function()
    refused(path, "copy fails")
  end)
  eq(read(path), "{half", "copy fails: the original stays")
  eq(uv.fs_lstat(path .. ".corrupt"), nil, "copy fails: no half copy")

  -- ── bad arguments ──
  for name, args in pairs({
    ["no path"] = { nil, decodes },
    ["no decoder"] = { root .. "/x", nil },
    ["empty path"] = { "", decodes },
    ["a folder path"] = { root .. "/x/", decodes },
    ["a NUL in the path"] = { root .. "/a\000b", decodes },
  }) do
    local res, _, why = may_replace(args[1], args[2])
    eq(res, false, name)
    ok(type(why) == "string", name .. ": a reason")
  end

  vim.fn.delete(root, "rf")
end
