-- TESTS/fs_copy_file_spec.lua -- lib.nvim.cross.fs.mutate.copy_file: the file that is there stays until the copy is
-- complete, and what a rename would change is kept.
--
-- A full disk is played by a stand-in for `uv.fs_copyfile`, and once for real by the file size limit of a child
-- process.

return function(H)
  local ok, eq = H.ok, H.eq
  local uv = vim.uv or vim.loop
  local copy = require("lib.nvim.cross.fs.mutate").copy_file
  local posix = vim.fn.has("win32") == 0
  local tmp = uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) or ""
  local root = tmp:gsub("\\", "/") .. "/copy-file"
  local state = root .. "/state"
  local copies = state .. "/lib.nvim/in_place"
  vim.fn.mkdir(state, "p")

  local function read(path)
    local f = io.open(path, "rb")
    if not f then
      return nil
    end
    local text = f:read("*a")
    f:close()
    return text
  end

  local function put(path, text, mode)
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
    if mode then
      uv.fs_chmod(path, tonumber(mode, 8))
    end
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

  local function mode(path)
    return ("%o"):format(uv.fs_stat(path).mode % 4096)
  end

  local function has(text, part, msg)
    ok(tostring(text):find(part, 1, true) ~= nil, msg .. ": " .. tostring(text))
  end

  local n = 0
  local function folder()
    n = n + 1
    local dir = root .. "/" .. n
    vim.fn.mkdir(dir)
    return dir
  end

  local real = {}
  for _, name in ipairs({ "fs_copyfile", "fs_rename", "fs_read", "fs_write" }) do
    real[name] = uv[name]
  end

  ---What libuv does when the disk is full: a part is written, then the target is removed.
  local function full_disk(from, to)
    put(to, "ne")
    uv.fs_unlink(to)
    return nil, ("ENOSPC: no space left on device: %s -> %s"):format(from, to), "ENOSPC"
  end

  local function no_rename()
    return nil, "EPERM: operation not permitted", "EPERM"
  end

  local function cases()
    -- the old file is there, whole, for as long as the copy runs; a killed editor leaves that
    do
      local dir = folder()
      local src, dst = put(dir .. "/src", "new\r\n\0"), put(dir .. "/dst", "old")
      local during = {}
      local function look(from, to, flags)
        local done, err, code = real.fs_copyfile(from, to, flags)
        during = { dst = read(dst), fresh = read(dir .. "/fresh"), beside = vim.fs.dirname(to) }
        return done, err, code
      end
      H.with_patched(uv, "fs_copyfile", look, function()
        eq((copy(src, dst)), true, "copy: over a file")
        eq(during.dst, "old", "copy: the old file is whole until the copy is complete")
        eq(during.beside, dir, "copy: which is made beside it")
        eq((copy(src, dir .. "/fresh")), true, "copy: to a new name")
        eq(during.fresh, nil, "copy: a new name is not taken before the copy is complete")
      end)
      eq(read(dst), "new\r\n\0", "copy: byte for byte")
      eq(read(dir .. "/fresh"), "new\r\n\0", "copy: the new name as well")
      eq(names(dir), "dst fresh src", "copy: nothing else is left")
    end

    -- a full disk
    do
      local dir = folder()
      local src, dst = put(dir .. "/src", "new"), put(dir .. "/dst", "old")
      local done, err
      H.with_patched(uv, "fs_copyfile", full_disk, function()
        done, err = copy(src, dst)
        eq((copy(src, dir .. "/fresh")), false, "full disk: a new name is reported")
      end)
      eq(done, false, "full disk: reported")
      eq(
        err,
        ("ENOSPC: no space left on device: %s -> %s"):format(src, dst),
        "full disk: the error is that of libuv and names the target"
      )
      eq(read(dst), "old", "full disk: the old file is whole")
      eq(names(dir), "dst src", "full disk: nothing is left, no half new file either")
    end

    -- one file under two names
    do
      local dir = folder()
      local src = put(dir .. "/src", "content")
      local tries = { { src, src }, { src, dir .. "/./src" } }
      if uv.fs_symlink(src, dir .. "/link") then
        vim.list_extend(tries, { { src, dir .. "/link" }, { dir .. "/link", src } })
      end
      if uv.fs_link(src, dir .. "/hard") then
        vim.list_extend(tries, { { src, dir .. "/hard" }, { dir .. "/hard", src } })
      end
      for _, pair in ipairs(tries) do
        local done, err = copy(pair[1], pair[2])
        local what = "same file, " .. vim.fs.basename(pair[1]) .. " -> " .. pair[2]:sub(#dir + 2)
        eq(done, false, what .. ": refused")
        has(err, "the same file", what .. ": the error says it")
        eq(read(src), "content", what .. ": nothing is lost")
      end
      -- the number of a file is not exact on Windows: above 2^53 it is rounded, and a neighbour can show the same
      local fstat, stat = uv.fs_fstat, uv.fs_stat
      local function copied_as_one(fields, from, to)
        local function alike(real_stat)
          return function(...)
            local st = real_stat(...)
            return st and vim.tbl_extend("force", st, fields)
          end
        end
        H.with_patched(uv, "fs_fstat", alike(fstat), function()
          H.with_patched(uv, "fs_stat", alike(stat), function()
            eq((copy(from, to)), true, "two files of one number: copied")
          end)
        end)
        eq(read(to), read(from), "two files of one number: the content")
      end
      local one, two = put(dir .. "/one", "1"), put(dir .. "/two", "2")
      uv.fs_utime(two, 1, 1)
      copied_as_one({ ino = 2 ^ 53 + 8 }, one, two)
      local time = { sec = 1, nsec = 0 }
      copied_as_one(
        { ino = 2 ^ 53 + 8, mtime = time, ctime = time, birthtime = time },
        one,
        put(dir .. "/longer", "longer")
      )
    end

    -- links
    do
      local dir = folder()
      local src = put(dir .. "/src", "new")
      vim.fn.mkdir(dir .. "/sub")
      local target = put(dir .. "/sub/target", "old")
      if uv.fs_symlink("sub/target", dir .. "/link") then
        eq((copy(src, dir .. "/link")), true, "link: copied")
        eq(uv.fs_lstat(dir .. "/link").type, "link", "link: stays one")
        eq(read(target), "new", "link: the file it leads to has the content")
        os.remove(target)
        eq((copy(src, dir .. "/link")), true, "link to nothing: copied")
        eq(uv.fs_lstat(dir .. "/link").type, "link", "link to nothing: stays one")
        eq(read(target), "new", "link to nothing: the file is made")
      else
        H.skipped("mutate.copy_file links", "no permission to create a symlink on this host")
      end
    end

    -- several names, a refused rename: in place, in pieces, and back when it fails
    do
      local dir = folder()
      local big = ("0123456789abcdef"):rep(160 * 1024) -- 2.5 MiB
      local old = ("old line\n"):rep(150 * 1024)
      local src, dst = put(dir .. "/src", big), put(dir .. "/dst", old)
      local linked = uv.fs_link(dst, dir .. "/dst2")
      local largest = 0
      local function measured(fd, size, at)
        local part, err, code = real.fs_read(fd, size, at)
        largest = math.max(largest, part and #part or 0)
        return part, err, code
      end
      local function written_in_place(what, stubs)
        H.with_patched(uv, "fs_rename", stubs.fs_rename or real.fs_rename, function()
          H.with_patched(uv, "fs_read", measured, function()
            eq((copy(src, dst)), true, what .. ": copied")
          end)
          ok(read(dst) == big, what .. ": byte for byte")
          ok(largest <= 1048576, what .. ": no more than a piece is in the memory: " .. largest)
          put(dst, old)
          -- by the handle, not by the file number: a rounded one may be that of another file
          local of_target, seen = {}, 0
          local open = uv.fs_open
          local done, err
          local function write(fd, text, at)
            if of_target[fd] then
              seen = seen + 1
              if seen == 2 then
                return nil, "ENOSPC: no space left on device", "ENOSPC"
              end
            end
            return real.fs_write(fd, text, at)
          end
          H.with_patched(uv, "fs_open", function(name, ...)
            local fd, open_err, code = open(name, ...)
            if fd then
              of_target[fd] = name == dst
            end
            return fd, open_err, code
          end, function()
            H.with_patched(uv, "fs_write", write, function()
              done, err = copy(src, dst)
            end)
          end)
          eq(done, false, what .. ", full disk: reported")
          has(err:match("^%u+: "), "ENOSPC: ", what .. ", full disk: the code comes first")
          ok(read(dst) == old, what .. ", full disk: the old content is back")
        end)
      end
      if linked then
        written_in_place("hard links", {})
        eq(uv.fs_stat(dst).nlink, 2, "hard links: still one file with two names")
        ok(read(dir .. "/dst2") == old, "hard links: the other name shows the same")
        os.remove(dir .. "/dst2")
      end
      written_in_place("rename refused", { fs_rename = no_rename })
      H.with_patched(uv, "fs_rename", no_rename, function()
        eq((copy(src, dir .. "/fresh")), true, "rename refused: a new file is made")
      end)
      ok(read(dir .. "/fresh") == big, "rename refused: byte for byte")
      eq(names(dir), "dst fresh src", "in place: nothing is left beside it")
      eq(names(copies), "", "in place: nor in the state folder")
    end

    -- what cannot be copied leaves the target alone
    do
      local dir = folder()
      local src, dst = put(dir .. "/src", "new"), put(dir .. "/dst", "old")
      local done, err = copy(dir .. "/none", dst)
      eq(done, false, "no source: refused")
      has(err:match("^%u+: "), "ENOENT: ", "no source: the code comes first")
      eq((copy(dir, dst)), false, "a folder as the source: refused")
      eq(read(dst), "old", "no source: the target stays")
      done, err = copy(src, dir)
      eq(done, false, "a folder as the target: refused")
      has(err:match("^%u+: "), "EISDIR: ", "a folder as the target: the code comes first")
      done, err = copy(src, dir .. "/no/where")
      eq(done, false, "no such folder: refused")
      has(err:match("^%u+: "), "ENOENT: ", "no such folder: the code comes first")
      ok(not err:find("copy-tmp", 1, true), "no such folder: no temp name in the error: " .. err)
      eq(names(dir), "dst src", "refused: nothing is left")
    end

    -- the caller's retry options reach the steps
    do
      local dir = folder()
      local src, dst = put(dir .. "/src", "new"), put(dir .. "/dst", "old")
      for _, name in ipairs({ "fs_copyfile", "fs_rename" }) do
        local calls, told = 0, {}
        H.with_patched(uv, name, function(...)
          calls = calls + 1
          if calls < 3 then
            return nil, "EBUSY: resource busy or locked", "EBUSY"
          end
          return real[name](...)
        end, function()
          local done = copy(src, dst, {
            attempts = 3,
            backoff_ms = 1,
            on_retry = function(_, err)
              told[#told + 1] = err:match("^%u+")
            end,
          })
          eq(done, true, "retry, " .. name .. ": copied with the third try")
        end)
        eq(table.concat(told, " "), "EBUSY EBUSY", "retry, " .. name .. ": the caller is told")
      end
      local done, err
      H.with_patched(uv, "fs_copyfile", function()
        return nil, "EBUSY: resource busy or locked", "EBUSY"
      end, function()
        done, err = copy(src, dst)
      end)
      eq(done, false, "a file in use: reported")
      has(err:match("^%u+: "), "EBUSY: ", "a file in use: the code comes first")
      eq(names(dir), "dst src", "retry: nothing is left")
    end

    if not posix then
      H.skipped("mutate.copy_file modes and limits", "POSIX only")
      return
    end

    -- modes, as uv.fs_copyfile gives them
    do
      local dir = folder()
      local src = put(dir .. "/src", "new", "640")
      copy(src, dir .. "/fresh")
      eq(mode(dir .. "/fresh"), "640", "mode: a new file has that of the source")
      local dst = put(dir .. "/dst", "old", "600")
      copy(src, dst)
      eq(mode(dst), "640", "mode: a replaced one too")
      local locked = put(dir .. "/locked", "locked", "444")
      eq((copy(locked, dst)), true, "mode: a write-protected source is copied")
      eq(mode(dst) .. read(dst), "444locked", "mode: and its copy is write-protected")

      -- neither the old nor the new content is open to more people than its own mode says
      for _, modes in ipairs({ { "600", "644" }, { "644", "600" } }) do
        local from = put(dir .. "/from", "new", modes[1])
        local two = put(dir .. "/two", "old", modes[2])
        uv.fs_link(two, dir .. "/three")
        local seen = {}
        H.with_patched(uv, "fs_write", function(fd, text, at)
          if text == "old" or text == "new" then -- not the lock
            seen[#seen + 1] = ("%o"):format(uv.fs_fstat(fd).mode % 512)
          end
          return real.fs_write(fd, text, at)
        end, function()
          eq((copy(from, two)), true, "mode, in place: copied")
          eq(table.concat(seen, " "), "600 600", "mode, in place: private while it is written")
          eq(mode(two), modes[1], "mode, in place: then that of the source")
          uv.fs_chmod(two, tonumber(modes[2], 8))
        end)
        H.with_patched(uv, "fs_write", function(fd, text, at)
          if text == "new" and uv.fs_fstat(fd).nlink == 2 then
            return nil, "ENOSPC: no space left on device", "ENOSPC"
          end
          return real.fs_write(fd, text, at)
        end, function()
          put(two, "old")
          eq((copy(from, two)), false, "mode, in place, full disk: reported")
        end)
        eq(mode(two) .. read(two), modes[2] .. "old", "mode, in place, full disk: as it was")
        os.remove(dir .. "/three")
        os.remove(two)
      end
    end

    -- for real: a child process that may write no more than a few KiB
    do
      local dir = folder()
      put(dir .. "/src", ("x"):rep(300000))
      put(dir .. "/dst", "old")
      put(
        root .. "/child.lua",
        ([[
          vim.opt.rtp:prepend(%q)
          local copy = require("lib.nvim.cross.fs.mutate").copy_file
          io.stdout:write(tostring(select(2, copy(%q, %q))), "\n")
          io.stdout:write(tostring(select(2, copy(%q, %q))), "\n")
        ]]):format(
          vim.fn.fnamemodify(debug.getinfo(copy, "S").source:sub(2), ":p:h:h:h:h:h:h:h"),
          dir .. "/src",
          dir .. "/dst",
          dir .. "/src",
          dir .. "/fresh"
        )
      )
      local res = vim
        .system({
          "sh",
          "-c",
          'trap "" XFSZ; ulimit -f 8; exec "$0" -n -i NONE --headless -u NONE -l "$1"',
          vim.v.progpath,
          root .. "/child.lua",
        }, { text = true, env = { XDG_STATE_HOME = state } })
        :wait(20000)
      local _, refused = res.stdout:gsub("EFBIG: ", "")
      eq(refused, 2, "file size limit: both are reported: " .. res.stdout .. res.stderr)
      eq(read(dir .. "/dst"), "old", "file size limit: the old file is whole")
      eq(names(dir), "dst src", "file size limit: nothing is left beside it")
    end

    if uv.getuid() == 0 then
      H.skipped("mutate.copy_file protection", "root may write everything")
      return
    end

    -- a write-protected target, and a folder that takes no new file
    do
      local dir = folder()
      local src, dst = put(dir .. "/src", "new"), put(dir .. "/dst", "old", "444")
      local done, err = copy(src, dst)
      eq(done, false, "write-protected: refused")
      has(err:match("^%u+: "), "EACCES: ", "write-protected: the code comes first")
      eq(read(dst), "old", "write-protected: the old content stays")
      uv.fs_chmod(dst, 420) -- 0644
      uv.fs_chmod(dir, 365) -- 0555
      eq((copy(src, dst)), true, "closed folder: copied in place")
      eq((copy(src, dir .. "/fresh")), false, "closed folder: a new file is refused")
      uv.fs_chmod(dir, 493) -- 0755
      eq(read(dst), "new", "closed folder: the new content")
      eq(names(dir), "dst src", "closed folder: nothing is left there")
    end
  end

  -- locks and copies of this spec stay out of the real state folder
  local stdpath = vim.fn.stdpath
  local ran, err = pcall(H.with_patched, vim.fn, "stdpath", function(what)
    return what == "state" and state or stdpath(what)
  end, cases)
  vim.fn.delete(root, "rf")
  if not ran then
    error(err, 0)
  end
end
