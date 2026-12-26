-- TESTS/fs_same_file_spec.lua — lib.nvim.fs.same_file

return function(H)
  local eq, ok = H.eq, H.ok
  local same_file = require("lib.nvim.fs.same_file")

  local BIG = 2 ^ 53
  local function stat(over)
    local st = {
      type = "file",
      dev = 7,
      ino = BIG * 4,
      nlink = 1,
      size = 3,
      birthtime = { sec = 100, nsec = 100 },
      mtime = { sec = 200, nsec = 0 },
      ctime = { sec = 300, nsec = 0 },
    }
    for k, v in pairs(over or {}) do
      st[k] = v
    end
    return st
  end
  local function is(a, b, want, name)
    local same, why = same_file(a, b)
    eq(same, want, name)
    eq(why ~= nil, want == nil, name .. ": says why only when it cannot be told")
  end

  is(stat(), stat(), nil, "a rounded number and everything else equal, no paths")
  is(
    stat({ ino = BIG - 1, size = 1 }),
    stat({ ino = BIG - 1, size = 9 }),
    true,
    "an exact number decides alone"
  )
  is(stat({ ino = 5 }), stat({ ino = 6 }), false, "two exact numbers")
  is(stat(), stat({ ino = BIG * 8 }), false, "two rounded numbers that differ")
  is(stat(), stat({ dev = 8 }), false, "another device")
  is(stat(), stat({ type = "directory" }), false, "another type")
  is(nil, stat(), nil, "the first is missing")
  is(stat(), nil, nil, "the second is missing")
  is(stat({ ino = 0 }), stat({ ino = 0 }), nil, "no file numbers")
  is(stat(), { type = "file", dev = 7 }, nil, "one without a number")
  is(stat(), stat({ birthtime = { sec = 100, nsec = 200 } }), false, "created at another time")
  is(stat(), stat({ birthtime = { sec = 0, nsec = 0 } }), nil, "no creation time on one side")
  local none = { sec = 0, nsec = 0 }
  is(stat({ birthtime = none }), stat({ birthtime = none }), nil, "no creation time on both")
  is(stat(), stat({ size = 4 }), nil, "written since, or another file")
  is(stat(), stat({ mtime = { sec = 200, nsec = 1 } }), nil, "another modification time")
  is(
    stat(),
    stat({ ctime = { sec = 301, nsec = 0 }, nlink = 2 }),
    nil,
    "a rename or hard link decides nothing"
  )

  -- ── all equal above 2^53: the paths decide, one row each ──
  local uv = vim.uv or vim.loop
  -- `real` maps a given path to what the disk calls it (false: cannot be resolved)
  local function rows(windows, real, list)
    local name = "lib.nvim.cross.platform.is_windows"
    local old = package.loaded[name]
    package.loaded[name] = function()
      return windows
    end
    local done, failure = pcall(H.with_patched, uv, "fs_realpath", function(path)
      local to = real[path]
      if to == false then
        return nil
      end
      return to or path
    end, function()
      for _, r in ipairs(list) do
        local same, why = same_file(stat(r.a), stat(r.b or r.a), r[1], r[2])
        eq(same, r[3], r.name)
        eq(why ~= nil, r[3] == nil, r.name .. ": says why only when it cannot be told")
      end
    end)
    package.loaded[name] = old
    if not done then
      error(failure, 0)
    end
  end
  local link = { type = "link" }
  rows(true, {
    ["C:/gone"] = false,
    ["S:/x"] = "//server/share/x",
    ["C:/alias"] = "C:/d/x",
  }, {
    { "C:/d/x", nil, nil, name = "one path is missing" },
    { "C:/d/x", "C:/gone", nil, name = "a path that cannot be resolved" },
    { "C:/d/x", "C:/alias", true, name = "resolved to one path" },
    { "C:/d/x", "C:/d/y", false, name = "two paths on a local drive, one name each" },
    { "C:/d/x", "C:/d/y", nil, a = { nlink = 2 }, name = "several names" },
    { "C:/d/x", "S:/x", nil, name = "a drive that leads to a share" },
    { "//localhost/c$/d/x", "C:/d/y", nil, name = "a share" },
    { "//?/UNC/server/share/x", "C:/d/y", nil, name = "a long UNC form" },
    { "C:/d/x", "C:/D/X", nil, name = "differ in case only" },
    { "C:\\d\\a", "C:\\d\\b", false, a = link, name = "two links in one folder" },
    { "C:/d/a", "C:/d/a", true, a = link, name = "one link" },
    { "C:/d/LONGNA~1", "C:/d/longname", nil, a = link, name = "a short name of a link" },
    { "C:/d/a.", "C:/d/a", nil, a = link, name = "a dot at the end of a link's name" },
  })
  rows(false, {}, {
    { "/d/x", "/d/x", true, name = "not Windows: one path" },
    { "/d/x", "/d/y", nil, name = "not Windows: two paths prove nothing" },
  })
  -- two links to one target are two links: only the folder is resolved
  rows(true, { ["C:/d/a"] = "C:/t", ["C:/d/b"] = "C:/t" }, {
    { "C:/d/a", "C:/d/b", false, a = link, name = "the name of a link is not resolved" },
  })
  is(stat({ ino = BIG }), stat({ ino = BIG, size = 4 }), nil, "2^53 itself counts as rounded")
  is(
    stat({ ino = -BIG * 4 }),
    stat({ ino = -BIG * 4, size = 4 }),
    nil,
    "a number with the top bit set"
  )

  -- real files: none of them may be taken for another
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local seen, rounded = {}, 0
  for i = 1, 300 do
    local path = ("%s/f%d"):format(dir, i)
    local fh = assert(io.open(path, "wb"))
    fh:write(("x"):rep(i))
    fh:close()
    local st = assert(uv.fs_lstat(path))
    if math.abs(st.ino) >= BIG then
      rounded = rounded + 1
    end
    seen[i] = st
  end
  local mistaken = 0
  for i = 1, #seen do
    for j = i + 1, #seen do
      if same_file(seen[i], seen[j]) == true then
        mistaken = mistaken + 1
      end
    end
  end
  eq(mistaken, 0, "real files: no two are taken for one")
  local one = dir .. "/f1"
  ok(same_file(seen[1], uv.fs_lstat(one), one, one) == true, "real files: a file is itself")
  -- different sizes: with one rounded number "cannot be told" is right, too
  ok(same_file(seen[1], seen[2], one, dir .. "/f2") ~= true, "real files: two files")
  if rounded == 0 then
    print("n/a  this machine gives no file numbers of 2^53 or more")
  end
  vim.fn.delete(dir, "rf")
end
