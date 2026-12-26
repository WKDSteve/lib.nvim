-- TESTS/fs_copy_file_same_spec.lua -- copy_file tells two files with the same rounded file number apart, and still
-- refuses to copy a file onto itself. Windows gives file numbers above 2^53, which a Lua number rounds: the stat
-- results here are played with such a number.

return function(H)
  local ok, eq = H.ok, H.eq
  local uv = vim.uv or vim.loop
  local copy = require("lib.nvim.cross.fs.mutate").copy_file
  local root = vim.fn.tempname():gsub("\\", "/")
  vim.fn.mkdir(root, "p")
  root = uv.fs_realpath(root):gsub("\\", "/")

  local function put(name, text)
    local path = root .. "/" .. name
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
    return path
  end
  local function read(path)
    local f = assert(io.open(path, "rb"))
    local text = f:read("*a")
    f:close()
    return text
  end

  ---Run `fn` while every file has the same number above 2^53 and the same times.
  ---@param birth integer  # seconds of the creation time; 0: the system keeps none
  local function rounded(birth, fn)
    local function alike(st)
      if st and st.type == "file" then
        st.ino = 2 ^ 53 + 8
        st.mtime, st.ctime = { sec = 1, nsec = 0 }, { sec = 1, nsec = 0 }
        st.birthtime = { sec = birth, nsec = 0 }
      end
      return st
    end
    local stat, fstat = uv.fs_stat, uv.fs_fstat
    H.with_patched(uv, "fs_stat", function(...)
      return alike(stat(...))
    end, function()
      H.with_patched(uv, "fs_fstat", function(...)
        return alike(fstat(...))
      end, fn)
    end)
  end

  for birth, what in pairs({ [1] = "with a creation time", [0] = "without one" }) do
    local src, dst = put("src" .. birth, "AAAA"), put("dst" .. birth, "BBBB")
    rounded(birth, function()
      local done, err = copy(src, dst)
      eq(done, true, what .. ": two files with one number are copied: " .. tostring(err))
      eq((copy(src, src)), false, what .. ": a file onto itself is refused")
    end)
    eq(read(dst), "AAAA", what .. ": the target has the content")
    eq(read(src), "AAAA", what .. ": the source is as it was")
  end

  local src = put("linked", "CCCC")
  if uv.fs_link(src, root .. "/other-name") then
    for _, birth in ipairs({ 1, 0 }) do
      rounded(birth, function()
        local done, err = copy(src, root .. "/other-name")
        eq(done, false, "a hard link of the source is refused")
        ok(tostring(err):match("^EINVAL: "), "a hard link: EINVAL: " .. tostring(err))
      end)
    end
    eq(read(src), "CCCC", "a hard link: the source is as it was")
  else
    H.skipped("copy_file hard link", "this file system makes no hard link")
  end

  if uv.fs_symlink(src, root .. "/link") then
    rounded(1, function()
      eq((copy(src, root .. "/link")), false, "a link to the source is refused")
    end)
    eq(read(src), "CCCC", "a link: the source is as it was")
  else
    H.skipped("copy_file symlink", "no permission to create a symlink on this host")
  end
  vim.fn.delete(root, "rf")
end
