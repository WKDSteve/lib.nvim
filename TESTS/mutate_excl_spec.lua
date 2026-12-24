-- TESTS/mutate_excl_spec.lua -- `excl` of lib.nvim.cross.fs.mutate.copy_file and .rename_file: a target that is there,
-- or turns up at the last moment, is not replaced.

return function(H)
  local ok, eq = H.ok, H.eq
  local uv = vim.uv or vim.loop
  local mutate = require("lib.nvim.cross.fs.mutate")
  local posix = vim.fn.has("win32") == 0
  local root = (uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) or "") .. "/excl"

  -- Windows gives a link back with backslashes
  local function slashes(path)
    return (tostring(path):gsub("\\", "/"))
  end
  vim.fn.mkdir(root, "p")

  local function read(path)
    local f = io.open(path, "rb")
    local text = f and f:read("*a")
    if f then
      f:close()
    end
    return text
  end

  local function put(path, text)
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
    return path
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

  ---Run `fn` with functions of libuv replaced.
  local function with_uv(stubs, fn)
    local name, stub = next(stubs)
    if not name then
      return fn()
    end
    local rest = vim.tbl_extend("force", {}, stubs)
    rest[name] = nil
    H.with_patched(uv, name, stub, function()
      with_uv(rest, fn)
    end)
  end

  local real = {}
  for _, name in ipairs({
    "fs_link",
    "fs_open",
    "fs_close",
    "fs_mkdir",
    "fs_rename",
    "fs_unlink",
    "fs_copyfile",
  }) do
    real[name] = uv[name]
  end

  local function no_link()
    return nil, "EPERM: operation not permitted", "EPERM"
  end

  ---`fn`, but somebody makes `path` right before it is called for the first time.
  local function too_late(name, path)
    local made = false
    return function(...)
      local args = { ... }
      if not made and vim.tbl_contains(args, path) then
        made = true
        put(path, "somebody's")
      end
      return real[name](...)
    end
  end

  eq(mutate.has_excl, true, "a plugin can ask for it")

  for _, op in ipairs({ "copy_file", "rename_file" }) do
    local function run(src, dst, stubs)
      local done, err
      with_uv(stubs or {}, function()
        done, err = mutate[op](src, dst, { excl = true })
      end)
      return done, err
    end
    local left = op == "copy_file" and " src" or ""

    for how, stubs in pairs({ ["hard link"] = {}, ["no hard links"] = { fs_link = no_link } }) do
      local what = op .. ", " .. how
      local dir = folder()
      local src, dst = put(dir .. "/src", "new"), dir .. "/dst"
      local inode = uv.fs_stat(src).ino
      eq(run(src, dst, stubs), true, what .. ": a free name is taken")
      eq(read(dst), "new", what .. ": the content")
      eq(names(dir), "dst" .. left, what .. ": nothing else is left")
      if op == "rename_file" and posix then
        eq(uv.fs_stat(dst).ino, inode, what .. ": it is the same file")
      end

      put(src, "new")
      put(dst, "old")
      local copied = 0
      local counting = vim.tbl_extend("force", {
        fs_copyfile = function(...)
          copied = copied + 1
          return real.fs_copyfile(...)
        end,
      }, stubs)
      local done, err = run(src, dst, counting)
      eq(done, false, what .. ", target there: refused")
      eq(copied, 0, what .. ", target there: before anything is copied")
      eq(
        err,
        ("EEXIST: file already exists: %s -> %s"):format(src, dst),
        what .. ", target there: the error"
      )
      eq(read(dst) .. read(src), "oldnew", what .. ", target there: nothing changes")
      eq(names(dir), "dst src", what .. ", target there: nothing is left")
      os.remove(dst)

      if uv.fs_symlink(dir .. "/nothing", dst) then
        done, err = run(
          src,
          dst,
          vim.tbl_extend("force", {
            fs_open = function(path, ...) -- as Windows does, also an exclusive open
              return real.fs_open(path == dst and uv.fs_readlink(dst) or path, ...)
            end,
          }, stubs)
        )
        eq(done, false, what .. ", link to nothing: refused")
        ok(err:find("^EEXIST: "), what .. ", link to nothing: " .. err)
        eq(
          slashes(uv.fs_readlink(dst)),
          slashes(dir .. "/nothing"),
          what .. ", link to nothing: it stays"
        )
        eq(names(dir), "dst src", what .. ", link to nothing: nothing is made")
        os.remove(dst)
      else
        H.skipped(what .. ", link to nothing", "no permission to create a symlink on this host")
      end

      -- it turns up after the look, before the name is given
      local late = how == "hard link" and { fs_link = too_late("fs_link", dst) }
        or { fs_link = no_link, fs_open = too_late("fs_open", dst) }
      done, err = run(src, dst, late)
      eq(done, false, what .. ", at the last moment: refused")
      ok(err:find("^EEXIST: "), what .. ", at the last moment: " .. err)
      eq(read(dst), "somebody's", what .. ", at the last moment: it stays")
      eq(read(src), "new", what .. ", at the last moment: so does the source")
      eq(names(dir), "dst src", what .. ", at the last moment: nothing is left")
    end

    -- no hard links: somebody writes into the empty file that holds the name
    do
      local dir = folder()
      local src, dst = put(dir .. "/src", "new"), dir .. "/dst"
      local claim
      local done, err = run(src, dst, {
        fs_link = no_link,
        fs_open = function(path, ...)
          local fd, open_err, code = real.fs_open(path, ...)
          claim = path == dst and fd or claim
          return fd, open_err, code
        end,
        fs_close = function(fd)
          if fd == claim then
            claim = nil
            put(dst, "somebody's")
          end
          return real.fs_close(fd)
        end,
      })
      eq(done, false, op .. ", the held name is written to: refused")
      ok(err:find("^EEXIST: "), op .. ", the held name is written to: " .. err)
      eq(read(dst), "somebody's", op .. ", the held name is written to: it stays")
      eq(names(dir), "dst src", op .. ", the held name is written to: nothing is left")
    end

    -- without the option as before
    do
      local dir = folder()
      local src, dst = put(dir .. "/src", "new"), put(dir .. "/dst", "old")
      eq((mutate[op](src, dst)), true, op .. " without excl: replaces")
      eq(read(dst), "new", op .. " without excl: the content")
    end
  end

  -- a copy where a temp file cannot be: a name so long that only that does not fit
  if posix then
    local dir = folder()
    local src, dst = put(dir .. "/src", "new"), dir .. "/" .. ("n"):rep(250)
    eq((mutate.copy_file(src, dst, { excl = true })), true, "long name: copied")
    eq(read(dst), "new", "long name: the content")
    os.remove(dst)
    local done, err
    H.with_patched(uv, "fs_copyfile", too_late("fs_copyfile", dst), function()
      done, err = mutate.copy_file(src, dst, { excl = true })
    end)
    eq(done, false, "long name, at the last moment: refused")
    ok(err:find("^EEXIST: "), "long name, at the last moment: " .. err)
    eq(read(dst), "somebody's", "long name, at the last moment: it stays")
  end

  -- a file that cannot leave its old name keeps it, and only it
  do
    local dir = folder()
    local src, dst = put(dir .. "/src", "new"), dir .. "/dst"
    local function busy(path)
      if path == src then
        return nil, "EBUSY: resource busy or locked", "EBUSY"
      end
      return real.fs_unlink(path)
    end
    local done, err
    H.with_patched(uv, "fs_unlink", busy, function()
      done, err = mutate.rename_file(src, dst, { excl = true, attempts = 2, backoff_ms = 1 })
    end)
    eq(done, false, "in use: reported")
    ok(err:find("^EBUSY: "), "in use: with the reason: " .. err)
    eq(names(dir), "src", "in use: the new name is taken back")
    -- gone in the meantime: the new name is the only one left
    H.with_patched(uv, "fs_unlink", function(path)
      real.fs_unlink(path)
      return nil, "ENOENT: no such file or directory", "ENOENT"
    end, function()
      done = mutate.rename_file(src, dst, { excl = true })
    end)
    eq(done, true, "the old name is gone already: renamed")
    eq(read(dst), "new", "the old name is gone already: the content is not lost")
  end

  -- a rename that fails leaves no empty file or folder at the new name
  do
    local dir = folder()
    vim.fn.mkdir(dir .. "/sub")
    put(dir .. "/src", "new")
    with_uv({
      fs_link = no_link,
      fs_rename = function()
        return nil, "EXDEV: cross-device link not permitted", "EXDEV"
      end,
    }, function()
      for _, name in ipairs({ "src", "sub" }) do
        local done, err = mutate.rename_file(dir .. "/" .. name, dir .. "/dst", { excl = true })
        eq(done, false, name .. ", another drive: reported")
        ok(err:find("^EXDEV: "), name .. ", another drive: the reason: " .. err)
      end
    end)
    eq(names(dir), "src sub", "another drive: nothing is left at the new name")
  end

  -- folders and links are renamed as what they are
  do
    local dir = folder()
    vim.fn.mkdir(dir .. "/sub")
    put(dir .. "/sub/file", "inside")
    eq(
      (mutate.rename_file(dir .. "/sub", dir .. "/moved", { excl = true })),
      true,
      "folder: renamed"
    )
    eq(read(dir .. "/moved/file"), "inside", "folder: with what is in it")
    vim.fn.mkdir(dir .. "/empty")
    local done, err = mutate.rename_file(dir .. "/moved", dir .. "/empty", { excl = true })
    eq(done, false, "folder, an empty one is there: refused")
    if posix then
      ok(err:find("^EEXIST: "), "folder, an empty one is there: " .. err)
      with_uv({ fs_mkdir = too_late("fs_mkdir", dir .. "/late") }, function()
        done = mutate.rename_file(dir .. "/moved", dir .. "/late", { excl = true })
      end)
      eq(done, false, "folder, at the last moment: refused")
      eq(read(dir .. "/late"), "somebody's", "folder, at the last moment: it stays")
      with_uv({
        fs_rename = function(from, to)
          put(to .. "/theirs", "somebody's")
          return real.fs_rename(from, to)
        end,
      }, function()
        done, err = mutate.rename_file(dir .. "/moved", dir .. "/filled", { excl = true })
      end)
      eq(done, false, "folder, the held name is filled: refused")
      ok(err:find("^EEXIST: "), "folder, the held name is filled: " .. err)
      eq(read(dir .. "/filled/theirs"), "somebody's", "folder, the held name is filled: it stays")
      eq(read(dir .. "/moved/file"), "inside", "folder: the source stays where it was")
    end
    if uv.fs_symlink("moved/file", dir .. "/link") then
      H.with_patched(uv, "fs_link", function(from, to)
        return real.fs_link(uv.fs_realpath(from), to) -- as macOS does
      end, function()
        done = mutate.rename_file(dir .. "/link", dir .. "/link2", { excl = true })
      end)
      eq(done, true, "link: renamed")
      eq(uv.fs_readlink(dir .. "/link2"), "moved/file", "link: it is still one")
      eq(uv.fs_lstat(dir .. "/link"), nil, "link: the old name is gone")
    end
  end

  vim.fn.delete(root, "rf")
end
