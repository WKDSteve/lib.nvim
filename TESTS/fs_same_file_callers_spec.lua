-- TESTS/fs_same_file_callers_spec.lua — where two different files with one rounded file number (Windows) must not
-- pass for one. The stat results are stand-ins, so this runs everywhere. `same_file` is one that cannot tell two
-- rounded numbers apart when all else agrees (files made right after each other do agree), unless `paths_know`.

local paths_know = false

local function spec(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop

  local BIG = 2 ^ 55 -- what a rounded file number looks like
  local ONE, OTHER = { sec = 100, nsec = 100 }, { sec = 101, nsec = 0 }

  local function stat(over)
    local st = {
      type = "file",
      dev = 7,
      ino = BIG,
      nlink = 1,
      size = 4,
      birthtime = ONE,
      mtime = { sec = 200, nsec = 0 },
      ctime = { sec = 300, nsec = 0 },
    }
    for k, v in pairs(over or {}) do
      st[k] = v
    end
    return st
  end

  ---Run `body` with stand-ins for functions of libuv.
  local function with_uv(stubs, body)
    local saved = {}
    for name, stub in pairs(stubs) do
      saved[name], uv[name] = uv[name], stub
    end
    local ran, err = pcall(body)
    for name, real in pairs(saved) do
      uv[name] = real
    end
    assert(ran, err)
  end

  -- ── trash: identity, is_same ────────────────────────────────────────────
  do
    local trash = require("lib.nvim.fs.trash")
    local now
    with_uv({
      fs_lstat = function()
        return vim.deepcopy(now)
      end,
    }, function()
      now = stat()
      local id = trash.identity("x")
      eq(trash.is_same("x", id), true, "trash: a rounded number, everything else equal")
      now = stat({ birthtime = OTHER })
      eq(trash.is_same("x", id), false, "trash: another file with the same rounded number")
      -- what was moved there since can bring the number, the size, the times and (NTFS) the creation time of the name
      now = stat({ ctime = { sec = 301, nsec = 0 } })
      eq(trash.is_same("x", id), false, "trash: only the change time tells it apart")

      now = stat({ type = "directory", ino = 5 })
      id = trash.identity("d")
      now = stat({ type = "directory", ino = 5, mtime = { sec = 999, nsec = 0 }, size = 9 })
      eq(trash.is_same("d", id), true, "trash: a folder that was written to is still that folder")
      now = stat({ type = "directory" })
      id = trash.identity("d")
      eq(trash.is_same("d", id), true, "trash: a folder with a rounded number, untouched")
      now = stat({ type = "directory", ctime = { sec = 301, nsec = 0 } })
      eq(trash.is_same("d", id), false, "trash: a rounded number does not name the folder alone")

      now = stat({ type = "directory", ino = -2 ^ 60 })
      id = trash.identity("m")
      now = stat({ type = "directory", ino = -2 ^ 60, birthtime = OTHER })
      eq(trash.is_same("m", id), false, "trash: a negative rounded number is no exact one")

      now = stat({ ino = 0 })
      id = trash.identity("n")
      eq(trash.is_same("n", id), true, "trash: no file numbers, the rest is equal")
      now = stat({ ino = 0, birthtime = OTHER })
      eq(trash.is_same("n", id), false, "trash: no file numbers, another creation time")
    end)
  end

  -- ── recycle bin: the second link ────────────────────────────────────────
  do
    local bin = require("lib.nvim.fs.trash.recycle_bin")
    local real_lstat, real_fstat = uv.fs_lstat, uv.fs_fstat
    local root = vim.fs.normalize(vim.fn.tempname(), { expand_env = false })
    vim.fn.mkdir(root, "p")

    local n = 0
    ---A held file, then what `after` makes of the world. Returns what `settle` says.
    ---@param after { sure: boolean, here: table, keep: table, open: table|nil, gone: boolean, unguarded: boolean }
    local function settled(after)
      n = n + 1
      local path = ("%s/f%d"):format(root, n)
      vim.fn.writefile({ "KEPT" }, path, "b")
      local looks = { here = {}, keep = {} }
      local function faked(st, over)
        if st then
          st.ino, st.birthtime = BIG, ONE
          for k, v in pairs(over) do
            st[k] = v
          end
        end
        return st
      end
      local held, out, guard
      with_uv({
        fs_lstat = function(p)
          local side = p:find(".keep-", 1, true) and looks.keep or looks.here
          return faked(real_lstat(p), side)
        end,
        fs_fstat = function(fd)
          return faked(real_fstat(fd), looks.open or {})
        end,
      }, function()
        held = bin.hold({ path })
        assert(held[1], "held")
        guard = held[1].guard
        held[1].sure = after.sure
        if after.gone then
          -- the program deleted it for good, and something else is at the path now
          assert(uv.fs_unlink(path))
          vim.fn.writefile({ "NEW!" }, path, "b")
        end
        if after.unguarded then
          assert(uv.fs_unlink(guard))
        end
        looks.here, looks.keep, looks.open = after.here, after.keep, after.open
        out = bin.settle(held, { { ok = false, err = "failed" } })
      end)
      return out[1], guard, path
    end

    local function kept(result, guard, what)
      eq(result.ok, false, what .. ": not a success")
      ok(uv.fs_lstat(guard), what .. ": the second link stays")
      eq(vim.fn.readfile(guard)[1], "KEPT", what .. ": with the content")
    end

    local res, guard =
      settled({ sure = true, gone = true, here = { birthtime = OTHER }, keep = { nlink = 1 } })
    kept(res, guard, "another file at the path, one link left")

    res, guard = settled({
      sure = false,
      gone = true,
      here = { birthtime = OTHER },
      keep = { nlink = 2 },
      open = { birthtime = OTHER },
    })
    kept(res, guard, "another file at the path, an old count")

    res, guard = settled({ sure = false, gone = true, here = { size = 99 }, keep = { nlink = 2 } })
    kept(res, guard, "it cannot be told what is at the path")

    -- an old attribute cache still shows the held file at the path, and the paths say so
    paths_know = true
    res, guard = settled({
      sure = false,
      gone = true,
      here = { mtime = ONE },
      keep = { nlink = 2, mtime = ONE },
      open = { birthtime = OTHER },
    })
    paths_know = false
    kept(res, guard, "what opens at the path is another file")

    -- it cannot be told, but the count is Windows' own and both names are there: the second one goes
    res, guard = settled({ sure = true, here = {}, keep = {} })
    eq(res.ok, false, "two names counted: not trashed")
    eq(res.err, "failed", "two names counted: what the program said")
    eq(uv.fs_lstat(guard), nil, "two names counted: no second link is left")

    -- into the bin (both names remain) with something new at the path: that is not the held file still being there
    res, guard =
      settled({ sure = true, gone = true, here = { birthtime = OTHER }, keep = { nlink = 2 } })
    eq(res.ok, true, "another file at the path, both names counted: the held one was taken")
    eq(uv.fs_lstat(guard), nil, "another file at the path, both names counted: the second one goes")

    -- the held file is still where it was: the second link goes, as before
    local path
    res, guard, path = settled({ sure = true, here = {}, keep = {} })
    eq(res.ok, false, "still there: not trashed")
    eq(uv.fs_lstat(guard), nil, "still there: no second link is left")
    ok(uv.fs_lstat(path), "still there: the file")

    -- without the second link only what was seen before the program ran is left to compare with: a move in between
    -- may have changed the creation time (NTFS hands on the one of the name), so that one does not count
    for _, sure in ipairs({ true, false }) do
      res, _, path = settled({
        sure = sure,
        unguarded = true,
        here = { birthtime = OTHER },
        keep = {},
        open = { birthtime = OTHER },
      })
      eq(res.path, path, "no second link, another creation time: the file is still there")
      eq(res.err, "failed", "no second link, another creation time: what the program said")
    end
    res = settled({ sure = true, unguarded = true, here = { size = 99 }, keep = {} })
    ok(res.err:find("nobody can tell", 1, true), "no second link, another size: not that file")

    -- two different files under the path and its second link: no safety to count on
    path = root .. "/swapped"
    vim.fn.writefile({ "S" }, path, "b")
    with_uv({
      fs_lstat = function(p)
        local st = real_lstat(p)
        if st then
          st.ino = BIG
          st.birthtime = p:find(".keep-", 1, true) and ONE or OTHER
        end
        return st
      end,
    }, function()
      eq(next(bin.hold({ path })), nil, "not held: the link is not the file at the path")
    end)
    vim.fn.delete(root, "rf")
  end

  -- ── rename that only takes a free name ──────────────────────────────────
  do
    local rename_new = require("lib.nvim.cross.fs.mutate._rename_new")

    ---A stand-in for libuv that keeps its files: a handle is the path. `meanwhile` runs when the claim is written.
    local function disk(meanwhile, over)
      local files = { from = "body" }
      local calls = {}
      local function note(what)
        calls[#calls + 1] = what
      end
      local io = {
        fs_lstat = function(p)
          if not files[p] then
            return nil, "ENOENT: no such file or directory: " .. p, "ENOENT"
          end
          return stat({ size = #files[p] })
        end,
        fs_link = function()
          return nil, "ENOSYS", "ENOSYS"
        end,
        fs_open = function(p, flags)
          if flags == "wx" then
            files[p] = ""
          end
          return p
        end,
        fs_write = function(fd, data)
          files[fd] = data
          return #data
        end,
        fs_read = function(fd, count)
          return files[fd]:sub(1, count)
        end,
        fs_close = function()
          if meanwhile then
            meanwhile(files)
            meanwhile = nil
          end
          return true
        end,
        fs_unlink = function(p)
          note("unlink " .. p)
          files[p] = nil
          return true
        end,
        fs_rename = function(a, b)
          note("rename " .. a .. " " .. b)
          return true
        end,
      }
      return vim.tbl_extend("force", io, over or {}), calls
    end

    -- the file that took the name is gone, and one of somebody else is there: every number and time agrees
    for what, text in pairs({
      ["an empty file"] = function()
        return ""
      end,
      ["a file of the same size"] = function(mark)
        return ("x"):rep(#mark)
      end,
    }) do
      local io, calls = disk(function(files)
        files.to = text(files.to)
      end)
      local done, _, code = rename_new(io, "from", "to")
      eq(done, nil, "claim, " .. what .. ": not renamed over it")
      eq(code, "EEXIST", "claim, " .. what .. ": the name is taken")
      eq(table.concat(calls, ", "), "", "claim, " .. what .. ": nothing is touched")
    end

    local io, calls = disk()
    eq(rename_new(io, "from", "to"), true, "claim: still the own one")
    eq(table.concat(calls, ", "), "rename from to", "claim: renamed")

    io, calls = disk(nil, {
      fs_rename = function()
        return nil, "EIO: i/o error", "EIO"
      end,
    })
    eq(rename_new(io, "from", "to"), nil, "claim: a rename that fails")
    eq(table.concat(calls, ", "), "unlink to", "claim: the own file goes again")

    io, calls = disk(nil, {
      fs_write = function()
        return nil, "ENOSPC: no space left", "ENOSPC"
      end,
    })
    local done, _, code = rename_new(io, "from", "to")
    eq(done, nil, "claim: cannot be written")
    eq(code, "ENOSPC", "claim: why")
    eq(table.concat(calls, ", "), "unlink to", "claim: nothing is left")

    ---A stand-in whose `fs_lstat` gives the answers of `looks[name]`, one after the other.
    local function fake(looks, over)
      local linked = {
        fs_lstat = function(p)
          local next_one = looks[p] and table.remove(looks[p], 1)
          if next_one then
            return next_one
          end
          return nil, "ENOENT: no such file or directory: " .. p, "ENOENT"
        end,
      }
      return vim.tbl_extend("force", linked, over or {})
    end

    -- the old name cannot be removed: the second name is taken back, but only that one
    local function stuck(second_look, first_look)
      local linked = fake({
        from = { stat(), first_look or stat({ nlink = 2 }) },
        to = { false, second_look },
      }, {
        fs_link = function()
          return true
        end,
      })
      local unlinked = {}
      linked.fs_unlink = function(p)
        unlinked[#unlinked + 1] = p
        if p == "from" then
          return nil, "EPERM: operation not permitted", "EPERM"
        end
        return true
      end
      eq(rename_new(linked, "from", "to"), nil, "stuck: it is reported")
      return table.concat(unlinked, " ")
    end
    eq(stuck(stat({ nlink = 2 })), "from to", "stuck: the second name is taken back")
    eq(stuck(stat({ birthtime = OTHER })), "from", "stuck: another file at the new name stays")
    eq(stuck(stat({ birthtime = OTHER, nlink = 2 })), "from", "stuck: also one with links")
    eq(stuck(stat()), "from", "stuck: the only name of a file stays")
  end

  -- ── moved buffers ───────────────────────────────────────────────────────
  do
    local root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    root = vim.fs.normalize(assert(uv.fs_realpath(root)), { expand_env = false })
    local real_lstat, real_stat = uv.fs_lstat, uv.fs_stat
    local real_scandir, real_next = uv.fs_scandir, uv.fs_scandir_next

    ---@param listed string[]  the names every folder below `root` shows
    ---@param looks table<string, table>  by the path below `root`: what lies there
    ---@param top? string[]  the names `root` itself shows, when they are others
    local function world(listed, looks, top)
      local function look(real)
        return function(p, ...)
          local below = p:gsub("\\", "/")
          if below:sub(1, #root + 1) == root .. "/" and looks[below:sub(#root + 2)] then
            return vim.deepcopy(looks[below:sub(#root + 2)])
          end
          return real(p, ...)
        end
      end
      return {
        fs_lstat = look(real_lstat),
        fs_stat = look(real_stat),
        fs_scandir = function(p)
          local folder = p:gsub("\\", "/"):gsub("/+$", "")
          if folder:sub(1, #root) == root then
            return { left = vim.list_slice(folder == root and top or listed) }
          end
          return real_scandir(p)
        end,
        fs_scandir_next = function(handle)
          if type(handle) == "table" then
            return table.remove(handle.left, 1)
          end
          return real_next(handle)
        end,
      }
    end

    local function planned(moved, buf, from, to)
      for _, item in ipairs(moved.plan(root .. "/" .. from, root .. "/" .. to)) do
        if item.buf == buf then
          return true
        end
      end
      return false
    end

    local moved = require("lib.nvim.fs.moved_buffers")
    local upper = vim.fn.bufadd(root .. "/A.TXT")
    with_uv(
      world({ "a.txt", "A.TXT" }, { ["a.txt"] = stat(), ["A.TXT"] = stat({ birthtime = OTHER }) }),
      function()
        eq(
          planned(moved, upper, "a.txt", "b.txt"),
          false,
          "moved: two entries with one rounded number"
        )
      end
    )
    with_uv(world({ "a.txt" }, { ["a.txt"] = stat(), ["A.TXT"] = stat() }), function()
      eq(planned(moved, upper, "a.txt", "b.txt"), true, "moved: one entry under both spellings")
    end)
    vim.api.nvim_buf_delete(upper, { force = true })

    -- a platform that knows the case, a folder that does not: is `OLD` the folder `old`? Both modules that ask the
    -- platform are loaded anew for it.
    local names = {
      "lib.nvim.cross.platform.case_blind",
      "lib.nvim.fs.same_path",
      "lib.nvim.fs.moved_buffers",
    }
    local saved = {}
    for i, name in ipairs(names) do
      saved[i], package.loaded[name] = package.loaded[name], nil
    end
    package.loaded[names[1]] = function()
      return false
    end
    local sensitive = require("lib.nvim.fs.moved_buffers")
    for i, name in ipairs(names) do
      package.loaded[name] = saved[i]
    end
    local below = vim.fn.bufadd(root .. "/OLD/x.md")
    local folder = stat({ type = "directory" })
    for _, case in ipairs({ { { "old", "OLD" }, false }, { { "old" }, true } }) do
      with_uv(
        world({ "x.md" }, {
          ["old/x.md"] = stat(),
          ["old/X.MD"] = stat(),
          ["old"] = folder,
          ["old/"] = folder,
          ["OLD"] = folder,
          ["OLD/"] = folder,
        }, case[1]),
        function()
          eq(
            planned(sensitive, below, "old/x.md", "old/y.md"),
            case[2],
            "moved: the folder of another spelling, one folder: " .. tostring(case[2])
          )
        end
      )
    end
    vim.api.nvim_buf_delete(below, { force = true })

    -- a server and a share in another spelling: there is nothing above them that could be listed
    if package.config:sub(1, 1) == "\\" then
      with_uv({
        fs_stat = function()
          return stat({ type = "directory" })
        end,
        fs_scandir = function()
          return nil
        end,
      }, function()
        eq(moved._one_folder("//SERVER/Share", "//server/share"), true, "moved: server and share")
        eq(
          moved._one_folder("//server/share/Old", "//server/share/old"),
          false,
          "moved: below them"
        )
      end)
    end
    vim.fn.delete(root, "rf")
  end

  -- ── read_bounded without following links ────────────────────────────────
  do
    local read_bounded = require("lib.nvim.fs.read_bounded")
    local path = vim.fn.tempname()
    vim.fn.writefile({ "body" }, path, "b")
    local real_lstat, real_fstat = uv.fs_lstat, uv.fs_fstat
    local function read(birth_of_opened)
      local content
      with_uv({
        fs_lstat = function(p)
          local st = real_lstat(p)
          st.ino, st.birthtime = BIG, ONE
          return st
        end,
        fs_fstat = function(fd)
          local st = real_fstat(fd)
          st.ino, st.birthtime = BIG, birth_of_opened
          return st
        end,
      }, function()
        content = read_bounded(path, 100, { follow_symlinks = false })
      end)
      return content
    end
    eq(read(ONE), "body", "read_bounded: the file that was looked at")
    eq(read(OTHER), nil, "read_bounded: another file with the same rounded number is opened")
    vim.fn.delete(path)
  end
end

---Run the spec with that `same_file`, and with modules loaded anew that keep it.
return function(H)
  local name = "lib.nvim.fs.same_file"
  local modules = {
    name,
    "lib.nvim.cross.fs.mutate",
    "lib.nvim.cross.fs.mutate._rename_new",
    "lib.nvim.fs.trash",
    "lib.nvim.fs.trash.recycle_bin",
    "lib.nvim.fs.moved_buffers",
    "lib.nvim.fs.read_bounded",
  }
  local real = require(name)
  local saved = {}
  for i, module in ipairs(modules) do
    saved[i], package.loaded[module] = package.loaded[module], nil
  end
  package.loaded[name] = function(a, b, path_a, path_b)
    local same, why = real(a, b)
    if same and math.abs(a.ino) >= 2 ^ 53 then
      if paths_know and path_a and path_b then
        return true
      end
      return nil, "the file number is rounded"
    end
    return same, why
  end
  local ran, err = pcall(spec, H)
  for i, module in ipairs(modules) do
    package.loaded[module] = saved[i]
  end
  assert(ran, err)
end
