-- TESTS/fs_write_atomic_cases_spec.lua -- lib.nvim.fs.write.atomic and .to_file where a rename is refused or would
-- change more than the content, and what is left when a step fails there.
--
-- A full disk is played by a stand-in for `uv.fs_write`, and once for real by the file size limit of a child process.

return function(H)
  local ok, eq = H.ok, H.eq
  local uv = vim.uv or vim.loop
  local atomic = require("lib.nvim.fs.write.atomic")
  local to_file = require("lib.nvim.fs.write.to_file")
  local posix = vim.fn.has("win32") == 0
  local root = (vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) or "")
    .. "/atomic-cases"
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

  local function put(path, text)
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
  end

  local function names(dir)
    local out = {}
    for name in vim.fs.dir(dir) do
      out[#out + 1] = name
    end
    table.sort(out)
    return table.concat(out, " ")
  end

  local function has(text, part, msg)
    ok(tostring(text):find(part, 1, true) ~= nil, msg .. ": " .. tostring(text))
  end

  ---A folder of its own for one case.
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
    local rest = vim.deepcopy(stubs)
    rest[name] = nil
    H.with_patched(uv, name, stub, function()
      with_uv(rest, fn)
    end)
  end

  local real = {}
  for _, name in ipairs({ "fs_write", "fs_open", "fs_fsync", "fs_rename", "fs_fstat", "hrtime" }) do
    real[name] = uv[name]
  end

  local function no_rename()
    return nil, "EPERM: operation not permitted", "EPERM"
  end

  ---A disk that takes three bytes of a text that is refused.
  local function full_for(refuse)
    return function(fd, text, at)
      if refuse(text) then
        real.fs_write(fd, text:sub(1, 3), at)
        return nil, "ENOSPC: no space left on device", "ENOSPC"
      end
      return real.fs_write(fd, text, at)
    end
  end

  local function cases()
    -- a file with several names
    do
      local dir = folder()
      local path, other = dir .. "/a", dir .. "/b"
      put(path, "the old content\n")
      if uv.fs_link(path, other) then
        ok(atomic(path, "new"), "hard link: atomic writes")
        eq(read(other), "new", "hard link: the other name has the same new content")
        ok(to_file(other, "longer than before"), "hard link: to_file writes")
        eq(read(path), "longer than before\n", "hard link: and so has the first")
        eq(uv.fs_stat(path).nlink, 2, "hard link: still one file with two names")
        eq(names(dir), "a b", "hard link: no copy is left")

        local done, err
        with_uv({
          fs_write = full_for(function(text)
            return text == "refused"
          end),
        }, function()
          done, err = atomic(path, "refused")
        end)
        eq(done, false, "hard link, full disk: reported")
        has(err, "ENOSPC", "hard link, full disk: with the reason")
        eq(read(other), "longer than before\n", "hard link, full disk: the old content is whole")
        eq(names(dir), "a b", "hard link, full disk: no copy is left")
      else
        H.skipped("fs.write.atomic hard links", "this file system has none")
      end
    end

    -- a link that points to nothing yet
    do
      local dir = folder()
      vim.fn.mkdir(dir .. "/sub")
      if uv.fs_symlink("sub/target", dir .. "/link") then
        uv.fs_symlink(dir .. "/link", dir .. "/chain")
        ok(atomic(dir .. "/chain", "one"), "dangling link: atomic writes")
        eq(uv.fs_lstat(dir .. "/chain").type, "link", "dangling link: stays a link")
        eq(uv.fs_lstat(dir .. "/link").type, "link", "dangling link: so does the one it leads to")
        eq(read(dir .. "/sub/target"), "one", "dangling link: the target is made")
        eq(names(dir .. "/sub"), "target", "dangling link: nothing beside it")
        os.remove(dir .. "/sub/target")
        ok(to_file(dir .. "/link", "two"), "dangling link: to_file writes")
        eq(read(dir .. "/sub/target"), "two\n", "dangling link: through the link")
        os.remove(dir .. "/sub/target")
        with_uv({
          fs_write = full_for(function()
            return true
          end),
        }, function()
          eq((atomic(dir .. "/link", "x")), false, "dangling link, full disk: reported")
        end)
        eq(names(dir .. "/sub"), "", "dangling link, full disk: no half file is made")

        uv.fs_symlink(dir .. "/round2", dir .. "/round1")
        uv.fs_symlink(dir .. "/round1", dir .. "/round2")
        eq((atomic(dir .. "/round1", "x")), false, "links in a circle: refused")
        eq(uv.fs_lstat(dir .. "/round1").type, "link", "links in a circle: left alone")
      else
        H.skipped("fs.write.atomic dangling link", "no permission to create a symlink on this host")
      end
    end

    -- a rename the system refuses, as Windows does while another program holds the file
    do
      local dir = folder()
      local path = dir .. "/f"
      put(path, "the old content\n")
      with_uv({ fs_rename = no_rename }, function()
        ok(atomic(path, "new"), "rename refused: atomic writes in place")
        eq(read(path), "new", "rename refused: the new content")
        ok(to_file(path, "newer"), "rename refused: to_file as well")
        eq(read(path), "newer\n", "rename refused: with its newline")
        ok(atomic(dir .. "/g", "fresh"), "rename refused: a new file is made")
        eq(read(dir .. "/g"), "fresh", "rename refused: with the content")
      end)
      eq(names(dir), "f g", "rename refused: nothing is left beside them")

      -- the temp file fits, the text in place does not
      local function second_time(text)
        local seen = 0
        return full_for(function(t)
          seen = seen + (t == text and 1 or 0)
          return t == text and seen == 2
        end)
      end
      for _, write in ipairs({ atomic, to_file }) do
        put(path, "the old content\n")
        local done, err
        with_uv({ fs_rename = no_rename, fs_write = second_time("bad\n") }, function()
          done, err = write(path, "bad\n")
        end)
        eq(done, false, "in place, full disk: reported")
        has(err, "ENOSPC", "in place, full disk: the reason")
        has(err, "rename failed", "in place, full disk: and why it was written in place")
        eq(read(path), "the old content\n", "in place, full disk: the old content is back")
        eq(names(dir), "f g", "in place, full disk: no copy is left")
      end
      with_uv({ fs_rename = no_rename, fs_write = second_time("bad") }, function()
        eq((atomic(dir .. "/h", "bad")), false, "in place, full disk: a new file is reported")
      end)
      eq(names(dir), "f g", "in place, full disk: and no part of it stays")

      -- the way back is barred as well: the copy is all there is
      local broken = false
      local done, err
      local of_path = {}
      with_uv({
        fs_rename = no_rename,
        fs_open = function(name, ...)
          local fd, open_err, code = real.fs_open(name, ...)
          if fd then
            of_path[fd] = name == path
          end
          return fd, open_err, code
        end,
        fs_write = function(fd, text, at)
          if text == "bad" and of_path[fd] then
            broken = true
            real.fs_write(fd, "###", at)
          end
          if broken then
            return nil, "EIO: i/o error", "EIO"
          end
          return real.fs_write(fd, text, at)
        end,
      }, function()
        done, err = atomic(path, "bad")
      end)
      eq(done, false, "no way back: reported")
      local copy = tostring(err):match("it is in (.-) %(written in place")
      ok(copy, "no way back: the error names the copy: " .. tostring(err))
      eq(read(copy), "the old content\n", "no way back: the copy is whole")
      if posix then
        eq(uv.fs_stat(copy).mode % 512, 384, "no way back: only the owner can read it")
      end
      os.remove(copy)

      -- no copy, no write
      put(path, "the old content\n")
      with_uv({
        fs_rename = no_rename,
        fs_open = function(name, ...)
          if name:find(".kept.", 1, true) then
            return nil, "ENOSPC: no space left on device", "ENOSPC"
          end
          return real.fs_open(name, ...)
        end,
      }, function()
        done, err = atomic(path, "new")
      end)
      eq(done, false, "no room for the copy: reported")
      has(err, "no copy", "no room for the copy: the error says it")
      eq(read(path), "the old content\n", "no room for the copy: the file is not touched")

      -- a full disk at the rename is no reason to touch the old file
      local in_place_opens = 0
      with_uv({
        fs_rename = function()
          return nil, "ENOSPC: no space left on device", "ENOSPC"
        end,
        fs_open = function(name, flags, mode)
          in_place_opens = in_place_opens + (flags == "r+" and 1 or 0)
          return real.fs_open(name, flags, mode)
        end,
      }, function()
        done = atomic(path, "new")
      end)
      eq(done, false, "rename, full disk: reported")
      eq(in_place_opens, 0, "rename, full disk: the file is not opened for writing")
      eq(names(dir), "f g", "rename, full disk: no temp file is left")
    end

    -- the flush is where a network share says that the bytes did not arrive
    do
      local dir = folder()
      put(dir .. "/f", "old")
      with_uv({
        fs_fsync = function()
          return nil, "ENOSPC: no space left on device", "ENOSPC"
        end,
      }, function()
        eq((atomic(dir .. "/f", "new")), false, "lost at the flush: reported")
      end)
      eq(read(dir .. "/f"), "old", "lost at the flush: the old content stays")
      eq(names(dir), "f", "lost at the flush: no temp file is left")
      with_uv({
        fs_fsync = function()
          return nil, "ENOTSUP: operation not supported on socket", "ENOTSUP"
        end,
      }, function()
        ok(atomic(dir .. "/f", "new"), "a file system that cannot flush still gets its bytes")
      end)
    end

    -- one call takes only a part
    do
      local dir = folder()
      local path = dir .. "/f"
      local text = ("0123456789\n"):rep(500)
      local stubs = {
        fs_write = function(fd, part, at)
          return real.fs_write(fd, part:sub(1, 700), at)
        end,
      }
      with_uv(stubs, function()
        ok(atomic(path, text), "partial writes: atomic goes on")
      end)
      ok(read(path) == text, "partial writes: every byte is there")
      put(path, "old")
      stubs.fs_rename = no_rename
      with_uv(stubs, function()
        ok(atomic(path, text), "partial writes: in place as well")
      end)
      ok(read(path) == text, "partial writes: every byte is there in place")
      with_uv({
        fs_write = function()
          return 0
        end,
      }, function()
        eq((atomic(path, "new")), false, "a disk that takes nothing: reported, no endless loop")
      end)
    end

    -- somebody has put a link where the temp file would go
    do
      local dir = folder()
      local path, victim = dir .. "/f", dir .. "/victim"
      put(victim, "precious")
      local planted = ("%s.atomic-tmp.%d.42"):format(path, uv.os_getpid())
      if uv.fs_symlink(victim, planted) then
        local asked = 0
        with_uv({
          hrtime = function()
            asked = asked + 1
            return asked == 1 and 42 or real.hrtime()
          end,
        }, function()
          ok(atomic(path, "new"), "taken temp name: another one is used")
        end)
        eq(asked, 2, "taken temp name: with the second try")
        eq(read(path), "new", "taken temp name: the file is written")
        eq(uv.fs_lstat(path).type, "file", "taken temp name: and is no link")
        eq(read(victim), "precious", "taken temp name: nothing is written through the link")
        ok(uv.fs_lstat(planted), "taken temp name: it is not ours to delete")
      end
    end

    -- another process is writing the same file in place
    do
      local dir = folder()
      local path = dir .. "/f"
      put(path, "old")
      local st = uv.fs_stat(path)
      local lock = ("%s/.%.0f-%.0f.lock"):format(copies, st.dev, st.ino)
      vim.fn.mkdir(copies, "p")
      put(lock, "1\nsomebody else")
      local released, early = false, false
      vim.defer_fn(function()
        released = true
        os.remove(lock)
      end, 100)
      with_uv({
        fs_rename = no_rename,
        fs_open = function(name, flags, mode)
          early = early or (flags == "r+" and not released)
          return real.fs_open(name, flags, mode)
        end,
      }, function()
        ok(atomic(path, "mine"), "two writers: the second one waits")
      end)
      eq(early, false, "two writers: and does not open the file before the first is done")
      eq(read(path), "mine", "two writers: then its content is there")
      eq(uv.fs_lstat(lock), nil, "two writers: the lock is gone")
    end

    -- a write-protected file; on Windows this is the read-only attribute
    if posix and uv.getuid() == 0 then
      H.skipped("fs.write.atomic protection", "root may write everything")
    else
      local dir = folder()
      local path = dir .. "/f"
      put(path, "old")
      uv.fs_chmod(path, 292) -- 0444
      for _, write in ipairs({ atomic, to_file }) do
        local done, err = write(path, "new")
        eq(done, false, "write-protected: refused")
        has(err, "write-protected", "write-protected: the error says it")
      end
      eq(read(path), "old", "write-protected: the old content stays")
      eq(names(dir), "f", "write-protected: nothing is left beside it")
      uv.fs_chmod(path, 420) -- so the folder can be removed again
    end

    if not posix then
      H.skipped("fs.write.atomic modes and owners", "POSIX only")
      return
    end

    -- a private file is private at every moment, its temp file and the copy too
    do
      local dir = folder()
      local path = dir .. "/secret"
      put(path, "old secret")
      uv.fs_chmod(path, 384) -- 0600
      local open_to_others = {}
      local function look()
        for name in vim.fs.dir(dir) do
          local st = uv.fs_stat(dir .. "/" .. name)
          if st and st.mode % 64 ~= 0 then
            open_to_others[#open_to_others + 1] = name
          end
        end
      end
      local stubs = {
        fs_write = function(...)
          look()
          return real.fs_write(...)
        end,
        fs_fsync = function(...)
          look()
          return real.fs_fsync(...)
        end,
      }
      with_uv(stubs, function()
        ok(atomic(path, "new secret"), "private file: written")
      end)
      stubs.fs_rename = no_rename
      with_uv(stubs, function()
        ok(atomic(path, "newer secret"), "private file: written in place")
      end)
      eq(table.concat(open_to_others, " "), "", "private file: nothing beside it is open to others")
      eq(uv.fs_stat(path).mode % 512, 384, "private file: its mode is kept")
      put(dir .. "/public", "x")
      uv.fs_chmod(dir .. "/public", 420) -- 0644
      ok(atomic(dir .. "/public", "y"), "public file: written")
      eq(uv.fs_stat(dir .. "/public").mode % 512, 420, "public file: its mode is kept")
    end

    -- a file of somebody else that we may write: it stays theirs
    do
      local dir = folder()
      local path = dir .. "/f"
      put(path, "old")
      local ino = uv.fs_stat(path).ino
      with_uv({
        fs_fstat = function(fd)
          local st = real.fs_fstat(fd)
          st.uid = st.uid + 1
          return st
        end,
        fs_fchown = no_rename,
      }, function()
        ok(atomic(path, "new"), "foreign owner: written")
      end)
      eq(read(path), "new", "foreign owner: the new content")
      eq(uv.fs_stat(path).ino, ino, "foreign owner: in the file that was there")
      eq(names(dir), "f", "foreign owner: nothing is left beside it")
    end

    -- the disk is really full: the limit lets 4 KiB through
    do
      local dir = folder()
      local path = dir .. "/f"
      local old = ("old\n"):rep(500)
      put(path, old)
      assert(uv.fs_link(path, dir .. "/second"))
      local lib = vim.api.nvim_get_runtime_file("lua/lib/nvim/fs/write/atomic/init.lua", false)[1]
      put(
        root .. "/child.lua",
        ([[
          vim.opt.rtp:prepend(%q)
          local ok, err = require("lib.nvim.fs.write.atomic")(%q, ("x"):rep(65536))
          io.stdout:write(ok and "written" or "refused " .. err)
          os.exit(0)
        ]]):format(
          vim.fn.fnamemodify(lib, ":p"):gsub("/lua/lib/nvim/fs/write/atomic/init%.lua$", ""),
          path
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
      has(res.stdout, "refused write failed: EFBIG", "file size limit: reported")
      eq(read(dir .. "/second"), old, "file size limit: the old content is whole")
      eq(names(dir), "f second", "file size limit: nothing is left beside it")
    end

    if uv.fs_stat("/dev/full") then
      local done, err = atomic("/dev/full", "x")
      eq(done, false, "/dev/full: reported")
      has(err, "ENOSPC", "/dev/full: with the reason")
      eq(uv.fs_stat("/dev/full").type, "char", "/dev/full: is still a device")
      ok(atomic("/dev/null", "x"), "/dev/null: takes it")
    end

    if uv.getuid() == 0 then
      H.skipped("fs.write.atomic protection", "root may write everything")
      return
    end

    -- a folder that takes no new file
    do
      local dir = folder()
      local path = dir .. "/f"
      put(path, "old")
      uv.fs_chmod(path, 384)
      uv.fs_chmod(dir, 365) -- 0555
      local during
      with_uv({
        fs_write = function(fd, text, at)
          if text == "new" then
            during = names(copies)
          end
          return real.fs_write(fd, text, at)
        end,
      }, function()
        ok(atomic(path, "new"), "closed folder: atomic writes")
      end)
      eq(read(path), "new", "closed folder: the new content")
      has(during, "f.kept.", "closed folder: the copy lies in the state folder meanwhile")
      ok(to_file(path, "newer"), "closed folder: to_file writes")
      eq(read(path), "newer\n", "closed folder: the newer content")
      with_uv({
        fs_write = full_for(function(text)
          return text == "bad"
        end),
      }, function()
        local done, err = atomic(path, "bad")
        eq(done, false, "closed folder, full disk: reported")
        has(err, "ENOSPC", "closed folder, full disk: the reason")
      end)
      eq(read(path), "newer\n", "closed folder, full disk: the old content is back")
      eq((atomic(dir .. "/g", "x")), false, "closed folder: a new file is refused")
      uv.fs_chmod(dir, 493) -- 0755
      eq(names(dir), "f", "closed folder: nothing is left there")
      eq(names(copies), "", "closed folder: nor in the state folder")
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
