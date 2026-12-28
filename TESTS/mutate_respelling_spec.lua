-- TESTS/mutate_respelling_spec.lua -- `Foo` to `foo` with lib.nvim.cross.fs.mutate.rename_file and `excl`.
--
-- A file system that ignores case is played by stand-ins for libuv: a name that is there is found in any case.

return function(H)
  local ok, eq = H.ok, H.eq
  local uv = vim.uv or vim.loop
  local mutate = require("lib.nvim.cross.fs.mutate")
  local root = (uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) or "") .. "/respelling"
  vim.fn.mkdir(root, "p")

  local function put(path, text)
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
    return path
  end

  local function read(path)
    local f = io.open(path, "rb")
    local text = f and f:read("*a")
    if f then
      f:close()
    end
    return text
  end

  local function names(dir)
    local out = {}
    for name in vim.fs.dir(dir) do
      out[#out + 1] = name
    end
    table.sort(out)
    return table.concat(out, " ")
  end

  local n = 0
  local function folder()
    n = n + 1
    local dir = root .. "/" .. n
    vim.fn.mkdir(dir)
    return dir
  end

  ---The name as it stands in the folder. A separator at the end stays: the file system gets the form of the path
  ---that the caller wrote.
  local function on_disk(path)
    local dir, name, trail = path:match("^(.*)/([^/]+)(/*)$")
    if dir and vim.fn.isdirectory(dir) == 1 then
      for entry in vim.fs.dir(dir) do
        if vim.fn.toupper(entry) == vim.fn.toupper(name) then -- as NTFS compares
          return dir .. "/" .. entry .. trail
        end
      end
    end
    return path
  end

  ---Run `fn` on a file system that ignores case.
  local function case_blind(fn)
    local stubs = {}
    for _, name in ipairs({ "fs_lstat", "fs_stat", "fs_open", "fs_unlink", "fs_mkdir" }) do
      local real = uv[name]
      stubs[name] = function(path, ...)
        return real(on_disk(path), ...)
      end
    end
    local link, rename = uv.fs_link, uv.fs_rename
    stubs.fs_link = function(from, to)
      return link(on_disk(from), on_disk(to))
    end
    stubs.fs_rename = function(from, to)
      local old, there = on_disk(from), on_disk(to)
      local one_entry = there:gsub("/+$", "") == old:gsub("/+$", "")
      return rename(old, one_entry and to or there)
    end
    local function with(name)
      local key, stub = next(stubs, name)
      if not key then
        return fn()
      end
      H.with_patched(uv, key, stub, function()
        with(key)
      end)
    end
    with(nil)
  end

  local excl = { excl = true }

  for _, pair in ipairs({
    { "Foo.txt", "foo.txt" },
    { "GRÖẞE.md", "größe.md" },
    { "λόγος", "ΛΌΓΟΣ" },
  }) do
    local dir = folder()
    local from, to = put(dir .. "/" .. pair[1], "text"), dir .. "/" .. pair[2]
    if names(dir) == pair[1] then -- macOS may hand back another form of the same letters
      local what = pair[1] .. " -> " .. pair[2]
      case_blind(function()
        eq(mutate.is_respelling(from, to), true, what .. ": one entry")
        local done, err = mutate.rename_file(from, to, excl)
        eq(done, true, what .. ": renamed: " .. tostring(err))
      end)
      eq(names(dir), pair[2], what .. ": the folder has the new name, and only that")
      eq(read(to), "text", what .. ": the content")
    end
  end

  -- a folder, also with a separator at the end
  do
    local dir = folder()
    vim.fn.mkdir(dir .. "/Sub")
    put(dir .. "/Sub/file", "inside")
    -- what reaches libuv below the stand-ins: `sub` to `SUB/` is a pair no caller wrote, and Windows has answered
    -- it with EINVAL on a hosted runner
    local asked
    local rename = uv.fs_rename
    H.with_patched(uv, "fs_rename", function(from, to)
      asked = from .. " -> " .. to
      return rename(from, to)
    end, function()
      case_blind(function()
        eq((mutate.rename_file(dir .. "/Sub", dir .. "/sub", excl)), true, "folder: renamed")
        eq(names(dir), "sub", "folder: the new name")
        local done, err = mutate.rename_file(dir .. "/sub/", dir .. "/SUB/", excl)
        eq(done, true, "folder/: renamed: " .. tostring(err))
      end)
    end)
    eq(asked, dir .. "/sub/ -> " .. dir .. "/SUB/", "folder/: the paths as the caller wrote them")
    eq(names(dir), "SUB", "folder/: the new name")
    eq(read(dir .. "/SUB/file"), "inside", "folder: what is in it")
  end

  -- everything else that is there is refused there, too
  do
    local dir = folder()
    vim.fn.mkdir(dir .. "/sub")
    local from = put(dir .. "/Foo", "one")
    put(dir .. "/Bar", "two")
    put(dir .. "/sub/foo", "three")
    case_blind(function()
      for _, to in ipairs({ "/bar", "/sub/FOO", "/Foo" }) do
        local done, err = mutate.rename_file(from, dir .. to, excl)
        eq(done, false, "Foo -> " .. to .. ": refused")
        ok(err:find("^EEXIST: "), "Foo -> " .. to .. ": " .. err)
      end
      local done, err = mutate.copy_file(from, dir .. "/foo")
      eq(done, false, "a copy onto itself: refused")
      ok(err:find("^EINVAL: "), "a copy onto itself: " .. err)
      done, err = mutate.copy_file(from, dir .. "/foo", excl)
      eq(done, false, "a copy onto itself with excl: refused")
      ok(err:find("^EEXIST: "), "a copy onto itself with excl: " .. err)
    end)
    eq(names(dir), "Bar Foo sub", "refused: nothing changes")
    eq(
      read(from) .. read(dir .. "/Bar") .. read(dir .. "/sub/foo"),
      "onetwothree",
      "refused: nor in the files"
    )
  end

  -- a file system that knows the case: `foo` is another entry, be it the same file
  do
    local dir = folder()
    local from = put(dir .. "/Foo", "one")
    if uv.fs_lstat(dir .. "/foo") then
      H.skipped("mutate.is_respelling with two entries", "this file system ignores case")
    else
      local to = put(dir .. "/foo", "two")
      local function refused(what)
        eq(mutate.is_respelling(from, to), false, what .. ": two entries")
        local done, err = mutate.rename_file(from, to, excl)
        eq(done, false, what .. ": refused")
        ok(err:find("^EEXIST: "), what .. ": " .. err)
        eq(names(dir), "Foo foo", what .. ": both stay")
      end
      refused("two files")
      -- also when the listing leaves one of them out
      local listed = uv.fs_scandir_next
      H.with_patched(uv, "fs_scandir_next", function(entries)
        local name, kind = listed(entries)
        if name == "Foo" then
          name, kind = listed(entries)
        end
        return name, kind
      end, function()
        eq(mutate.is_respelling(from, to), false, "two files, one listed: no")
      end)
      eq(read(from) .. read(to), "onetwo", "two files: with their content")
      -- the number of a file is not exact on Windows: two files can seem to have the same
      local lstat = uv.fs_lstat
      H.with_patched(uv, "fs_lstat", function(path)
        local st = lstat(path)
        return st and vim.tbl_extend("force", st, { ino = 7 })
      end, function()
        refused("two files of one number")
      end)
      os.remove(to)
      if uv.fs_link(from, to) then
        refused("two hard links")
        uv.fs_link(from, dir .. "/other")
        eq(mutate.is_respelling(from, dir .. "/other"), false, "a hard link of another name: no")
        os.remove(dir .. "/other")
        eq(uv.fs_stat(from).nlink, 2, "two hard links: still two names")
      end
      -- a hard link in another folder is none either
      vim.fn.mkdir(dir .. "/sub")
      os.remove(to)
      if uv.fs_link(from, dir .. "/sub/foo") then
        eq(mutate.is_respelling(from, dir .. "/sub/foo"), false, "another folder: no")
        eq((mutate.rename_file(from, dir .. "/sub/foo", excl)), false, "another folder: refused")
      end
      -- a folder that cannot be listed: in doubt no
      uv.fs_link(from, to)
      H.with_patched(uv, "fs_scandir", function()
        return nil, "EACCES: permission denied", "EACCES"
      end, function()
        eq(mutate.is_respelling(from, to), false, "no listing: no")
      end)
    end
  end

  vim.fn.delete(root, "rf")
end
