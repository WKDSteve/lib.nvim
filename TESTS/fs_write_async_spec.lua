-- TESTS/fs_write_async_spec.lua -- lib.nvim.fs.write.async and .batch: the rules of fs.write.atomic without blocking,
-- in order, and to the end when Neovim quits.

return function(H)
  local ok, eq = H.ok, H.eq
  local uv = vim.uv or vim.loop
  local write = require("lib.nvim.fs.write.async")
  local batch = require("lib.nvim.fs.write.batch")
  local posix = vim.fn.has("win32") == 0
  local root = (uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) or "") .. "/async-cases"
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

  local n = 0
  local function folder()
    n = n + 1
    local dir = root .. "/" .. n
    vim.fn.mkdir(dir)
    return dir
  end

  ---Write and wait for the answer, which has to come once and after the call.
  local function put_async(path, text)
    local calls, returned, done, err = 0, false, nil, nil
    write(path, text, function(...)
      ok(returned, "the callback comes after the call")
      calls = calls + 1
      done, err = ...
    end)
    returned = true
    ok(
      vim.wait(10000, function()
        return calls > 0
      end, 2),
      "the callback comes"
    )
    vim.wait(30)
    eq(calls, 1, "the callback comes once")
    return done, err
  end

  local real = {}
  for _, name in ipairs({ "fs_write", "fs_open", "fs_rename" }) do
    real[name] = uv[name]
  end

  ---A stand-in for a function of libuv that answers with an error where `refuse` says so.
  local function failing(name, refuse, message)
    return function(...)
      local args = { ... }
      local cb = args[#args]
      if refuse(...) then
        if type(cb) == "function" then
          -- as libuv answers: outside the main loop, where vim.fn is not to be called
          local timer = assert(uv.new_timer())
          timer:start(0, 0, function()
            timer:close()
            cb(message)
          end)
          return true
        end
        return nil, message, message:match("^%u+")
      end
      return real[name](...)
    end
  end
  local FULL = "ENOSPC: no space left on device"
  local function no_rename()
    return failing("fs_rename", function()
      return true
    end, "EPERM: operation not permitted")
  end

  local function cases()
    -- the plain write
    do
      local dir = folder()
      eq((put_async(dir .. "/f", "one")), true, "a new file")
      eq(read(dir .. "/f"), "one", "with the bytes as given")
      eq((put_async(dir .. "/f", "two")), true, "again")
      eq(read(dir .. "/f"), "two", "with the new content")
      eq(names(dir), "f", "nothing beside it")
      local done, err = put_async(dir .. "/f", nil)
      eq(done, false, "content that is no string: answered")
      ok(err ~= nil, "with a reason")
      eq(read(dir .. "/f"), "two", "and nothing written")
    end

    -- an error nobody expects is an answer as well, and holds up no later write
    do
      local dir = folder()
      for _, name in ipairs({ "fs_open", "hrtime" }) do
        local original = uv[name]
        H.with_patched(uv, name, function(...)
          -- only lib's own calls fail: `vim.wait`, which waits for the answer below, reads the clock itself in newer
          -- Neovims, and how its source is named differs per system
          if debug.traceback():gsub("\\", "/"):find("lib/nvim/fs/", 1, true) then
            error("boom")
          end
          return original(...)
        end, function()
          local done, err = put_async(dir .. "/f", "one")
          eq(done, false, "a raised error: answered")
          has(err, "boom", "a raised error: with the reason")
        end)
      end
      eq((put_async(dir .. "/f", "two")), true, "a raised error: the next write goes on")
    end

    -- a full disk
    do
      local dir = folder()
      put(dir .. "/f", "the old content")
      H.with_patched(
        uv,
        "fs_write",
        failing("fs_write", function(fd, text)
          if text == "bad" then
            real.fs_write(fd, "b", 0)
            return true
          end
        end, FULL),
        function()
          local done, err = put_async(dir .. "/f", "bad")
          eq(done, false, "full disk: reported")
          has(err, "ENOSPC", "full disk: the reason")
          eq(read(dir .. "/f"), "the old content", "full disk: the old content is whole")
          local all, results
          batch({
            { path = dir .. "/f", content = "bad" },
            { path = dir .. "/g", content = "good" },
          }, function(...)
            all, results = ...
          end)
          vim.wait(10000, function()
            return results ~= nil
          end, 2)
          eq(all, false, "full disk: the batch says it")
          eq(results[1].ok, false, "full disk: for the file it hit")
          eq(results[2].ok, true, "full disk: the other one is written")
        end
      )
      eq(names(dir), "f g", "full disk: no temp file is left")
    end

    -- a call that takes only a part
    do
      local dir = folder()
      local text = ("0123456789\n"):rep(500)
      H.with_patched(uv, "fs_write", function(fd, part, at, cb)
        return real.fs_write(fd, part:sub(1, 700), at, cb)
      end, function()
        eq((put_async(dir .. "/f", text)), true, "partial writes: written")
      end)
      ok(read(dir .. "/f") == text, "partial writes: every byte is there")
    end

    -- where a rename is wrong or refused
    do
      local dir = folder()
      local path = dir .. "/f"
      put(path, "the old content")
      H.with_patched(uv, "fs_rename", no_rename(), function()
        eq((put_async(path, "new")), true, "rename refused: written in place")
        eq(read(path), "new", "rename refused: the new content")
      end)
      if uv.fs_link(path, dir .. "/g") then
        eq((put_async(path, "both")), true, "hard link: written")
        eq(read(dir .. "/g"), "both", "hard link: under both names")
      end
      eq(names(copies), "", "in place: no lock is left")
      if uv.fs_symlink("later", dir .. "/link") then
        eq((put_async(dir .. "/link", "x")), true, "dangling link: written")
        eq(uv.fs_lstat(dir .. "/link").type, "link", "dangling link: stays a link")
        eq(read(dir .. "/later"), "x", "dangling link: its target is made")
      end
      if posix and uv.getuid() ~= 0 then
        uv.fs_chmod(path, 292) -- 0444
        local done, err = put_async(path, "gone")
        eq(done, false, "write-protected: refused")
        has(err, "write-protected", "write-protected: the error says it")
        eq(read(path), "both", "write-protected: the content stays")
        uv.fs_chmod(path, 420)
        local closed = folder()
        put(closed .. "/f", "old")
        uv.fs_chmod(closed, 365) -- 0555
        eq((put_async(closed .. "/f", "new")), true, "closed folder: written")
        uv.fs_chmod(closed, 493)
        eq(read(closed .. "/f"), "new", "closed folder: the new content")
      end
    end

    -- the last write of a file is what stays, whatever name it is called by
    do
      local dir = folder()
      put(dir .. "/f", "old")
      local paths = { dir .. "/f", dir .. "/../" .. n .. "/f" }
      if uv.fs_symlink(dir .. "/f", dir .. "/link") then
        paths[#paths + 1] = dir .. "/link"
      end
      local function race(targets, target, first_slow)
        local left, order = 30, {}
        local slowed = false
        local open = uv.fs_open
        H.with_patched(uv, "fs_open", function(name, flags, mode, cb)
          -- the first write is the slowest one: without an order it would come last
          if first_slow and not slowed and type(cb) == "function" then
            slowed = true
            vim.defer_fn(function()
              open(name, flags, mode, cb)
            end, 100)
            return true
          end
          return open(name, flags, mode, cb)
        end, function()
          for i = 1, 30 do
            write(
              targets[i % #targets + 1],
              ("%02d"):format(i):rep(5000 - 100 * i),
              function(done, err)
                ok(done, "in order: written: " .. tostring(err))
                left = left - 1
                order[#order + 1] = i
              end
            )
          end
          vim.wait(20000, function()
            return left == 0
          end, 2)
        end)
        eq(left, 0, "in order: all have answered")
        for i, got in ipairs(order) do
          eq(got, i, "in order: the answers too")
        end
        ok(read(target) == ("30"):rep(2000), "in order: the last one stays, unmixed")
      end
      race(paths, dir .. "/f", true)
      race({ dir .. "/new" }, dir .. "/new", true)
      if uv.fs_link(dir .. "/f", dir .. "/g") then
        race({ dir .. "/f", dir .. "/g" }, dir .. "/g", true)
      end
    end

    -- a relative path means the folder of the call, also when the write has to wait
    do
      local dir, elsewhere = folder(), folder()
      local cwd = vim.fn.getcwd()
      vim.cmd.cd({ args = { dir }, mods = { silent = true } })
      local left = 2
      for i = 1, 2 do
        write("sub/f", tostring(i), function()
          left = left - 1
        end)
      end
      vim.cmd.cd({ args = { elsewhere }, mods = { silent = true } })
      vim.wait(10000, function()
        return left == 0
      end, 2)
      vim.cmd.cd({ args = { cwd }, mods = { silent = true } })
      eq(read(dir .. "/sub/f"), "2", "relative path: written where it was asked for")
    end

    -- another process holds the lock: the editor goes on meanwhile
    do
      local dir = folder()
      local path = dir .. "/f"
      put(path, "old")
      local st = uv.fs_stat(path)
      local lock = ("%s/.%.0f-%.0f.lock"):format(copies, st.dev, st.ino)
      vim.fn.mkdir(copies, "p")
      put(lock, "1\nsomebody else")
      local done
      local waits = 0
      local wait = vim.wait
      H.with_patched(uv, "fs_rename", no_rename(), function()
        H.with_patched(vim, "wait", function(...)
          waits = waits + 1
          return wait(...)
        end, function()
          write(path, "new", function(...)
            done = { ... }
          end)
          wait(150)
        end)
        eq(done, nil, "locked: the write waits")
        eq(read(path), "old", "locked: and has not touched the file")
        eq(waits, 0, "locked: without blocking the editor")
        os.remove(lock)
        wait(10000, function()
          return done ~= nil
        end, 2)
      end)
      eq(done and done[1], true, "locked: written once the lock is free")
      eq(read(path), "new", "locked: the new content")
    end

    -- a batch larger than the number of files the process may hold open
    if posix then
      local dir = folder()
      put(
        root .. "/many.lua",
        ([[
          vim.opt.rtp:prepend(%q)
          local entries, all, results = {}, nil, nil
          for i = 1, 400 do
            entries[i] = { path = %q .. "/" .. i, content = "x" .. i }
          end
          require("lib.nvim.fs.write.batch")(entries, function(...)
            all, results = ...
          end)
          vim.wait(20000, function() return all ~= nil end, 2)
          io.stdout:write(tostring(all), " ", #(results or {}))
        ]]):format(vim.fn.getcwd(), dir)
      )
      local res = vim
        .system({
          "sh",
          "-c",
          'ulimit -n 100; exec "$0" -n -i NONE --headless -u NONE -l "$1"',
          vim.v.progpath,
          root .. "/many.lua",
        }, { text = true })
        :wait(30000)
      eq(res.stdout, "true 400", "many files: all are written")
      eq(#vim.fn.readdir(dir), 400, "many files: and nothing beside them")
    end

    -- quitting in the middle of a write in place: between the new bytes and the cut the file is a mixture
    do
      local dir = folder()
      put(dir .. "/f", ("old"):rep(50))
      if uv.fs_link(dir .. "/f", dir .. "/g") then
        put(
          root .. "/quit.lua",
          ([[
            vim.opt.rtp:prepend(%q)
            local uv = vim.uv
            local cut = uv.fs_ftruncate
            uv.fs_ftruncate = function(fd, size, cb)
              vim.schedule(function() vim.cmd("qa!") end)
              local timer = uv.new_timer()
              timer:start(300, 0, function()
                timer:close()
                cut(fd, size, cb)
              end)
              return true
            end
            require("lib.nvim.fs.write.async")(%q, "new", function() end)
          ]]):format(vim.fn.getcwd(), dir .. "/f")
        )
        local res = vim
          .system({
            vim.v.progpath,
            "-n",
            "-i",
            "NONE",
            "--headless",
            "-u",
            "NONE",
            "-c",
            "luafile " .. root .. "/quit.lua",
          }, { text = true, env = { XDG_STATE_HOME = state } })
          :wait(20000)
        eq(res.code, 0, "quitting: the editor ends: " .. tostring(res.stderr))
        eq(read(dir .. "/g"), "new", "quitting: the write is finished first")
        eq(names(dir), "f g", "quitting: no copy is left")
      end
    end
  end

  -- locks and copies of this spec stay out of the real state folder
  local stdpath = vim.fn.stdpath
  local ran, err = pcall(H.with_patched, vim.fn, "stdpath", function(what)
    assert(not vim.in_fast_event(), "E5560: stdpath must not be called in a fast event context")
    return what == "state" and state or stdpath(what)
  end, cases)
  vim.fn.delete(root, "rf")
  if not ran then
    error(err, 0)
  end
end
