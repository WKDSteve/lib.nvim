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

  is(stat(), stat(), true, "a rounded number and everything else equal")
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
    true,
    "a rename or hard link changes nothing"
  )
  is(stat({ ino = BIG }), stat({ ino = BIG, size = 4 }), nil, "2^53 itself counts as rounded")
  is(
    stat({ ino = -BIG * 4 }),
    stat({ ino = -BIG * 4, size = 4 }),
    nil,
    "a number with the top bit set"
  )

  -- real files: none of them may be taken for another
  local uv = vim.uv or vim.loop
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
  ok(same_file(seen[1], uv.fs_lstat(dir .. "/f1")) == true, "real files: a file is itself")
  if rounded == 0 then
    print("n/a  this machine gives no file numbers of 2^53 or more")
  end
  vim.fn.delete(dir, "rf")
end
