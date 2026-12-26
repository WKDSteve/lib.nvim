-- TESTS/fs_moved_buffers_spec.lua — lib.nvim.fs.moved_buffers
--
-- Windows leaves the link in the name of a buffer. Elsewhere Neovim resolves it, unless the link was not there yet when
-- the buffer got its name: so the buffers are made first and the link afterwards, and no name is made up here.

return function(H)
  local eq, ok = H.eq, H.ok
  local entry_key = require("lib.nvim.fs.entry_key")
  local moved = require("lib.nvim.fs.moved_buffers")
  local api, uv = vim.api, vim.uv or vim.loop
  local cwd = vim.fn.getcwd()

  local root, real, link, made
  local as_link = { dir = true, junction = true }

  local function entry(buf)
    return entry_key(api.nvim_buf_get_name(buf))
  end
  local function text(buf)
    return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  end
  local function edit(buf, line)
    api.nvim_buf_set_lines(buf, 0, -1, false, { line })
  end

  ---Buffers for these paths below `root`, those through the link with the link in their name.
  ---@return integer[]|nil  nil when no link can be made here
  local function open(tails)
    local bufs = {}
    for i, tail in ipairs(tails) do
      bufs[i] = vim.fn.bufadd(root .. tail)
      vim.bo[bufs[i]].buflisted = true
      made[#made + 1] = bufs[i]
    end
    if not uv.fs_lstat(link) then
      local linked, why = uv.fs_symlink(real, link, as_link)
      if not linked then
        print("n/a  this system lets the account make no link to a folder: " .. tostring(why))
        return nil
      end
    end
    for _, buf in ipairs(bufs) do
      local loaded, why = pcall(vim.fn.bufload, buf)
      if not loaded then
        -- Neovim 0.13 looks at the links again while it reads: a name from before the link was there cannot be loaded
        assert(tostring(why):find("E812", 1, true), why)
        print("n/a  this Neovim loads no buffer that has a link in its name")
        return nil
      end
    end
    return bufs
  end

  ---Plan, rename on the disk, follow.
  ---@return Lib.Fs.LeftBuffer[] left
  ---@return integer count
  ---@return table<integer, string> planned  the name each buffer was to get
  local function rename(from, to, settle)
    local plan = moved.plan(from, to)
    local planned = {}
    for _, item in ipairs(plan) do
      planned[item.buf] = item.to:gsub("\\", "/")
    end
    assert(uv.fs_rename(from, to))
    local left, count = moved.follow(plan, settle)
    return left, count, planned
  end

  ---Every case has a project of its own.
  local function case(fn)
    root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/real/old/sub", "p")
    root = vim.fs.normalize(assert(uv.fs_realpath(root)), { expand_env = false })
    real, link, made = root .. "/real", root .. "/link", {}
    vim.fn.writefile({ "disk" }, real .. "/a.txt")
    vim.fn.writefile({ "deep" }, real .. "/old/sub/d.txt")
    local ran, err = pcall(fn)
    -- Windows deletes no folder a process works in
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    for _, buf in ipairs(made) do
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
    if not uv.fs_unlink(link) then
      uv.fs_rmdir(link)
    end
    vim.fn.delete(root, "rf")
    if not ran then
      error(err, 0)
    end
  end

  for _, by in ipairs({ "/real", "/link" }) do
    case(function()
      local bufs = open({ "/link/a.txt", "/link/old/sub/d.txt" })
      if not bufs then
        return
      end
      local left, count, planned = rename(root .. by .. "/a.txt", root .. by .. "/b.txt")
      eq(#left, 0, "file by " .. by .. ": nothing is left")
      eq(count, 1, "file by " .. by .. ": one buffer")
      eq(planned[bufs[1]], link .. "/b.txt", "file by " .. by .. ": it keeps the way it was opened")
      eq(entry(bufs[1]), real .. "/b.txt", "file by " .. by .. ": it follows")
      edit(bufs[1], "saved")
      api.nvim_buf_call(bufs[1], function()
        vim.cmd("silent write")
      end)
      eq(
        vim.fn.readfile(real .. "/b.txt")[1],
        "saved",
        "file by " .. by .. ": :w writes the new file"
      )
      eq(uv.fs_lstat(real .. "/a.txt"), nil, "file by " .. by .. ": and not the old one again")

      left, count, planned = rename(root .. by .. "/old", root .. by .. "/new")
      eq(#left + count, 1, "folder by " .. by .. ": one buffer")
      eq(planned[bufs[2]], link .. "/new/sub/d.txt", "folder by " .. by .. ": the same way")
      eq(entry(bufs[2]), real .. "/new/sub/d.txt", "folder by " .. by .. ": it follows")
    end)
  end

  -- into another folder: there is no way through the link to keep
  case(function()
    local bufs = open({ "/link/a.txt" })
    if not bufs then
      return
    end
    rename(real .. "/a.txt", real .. "/old/sub/a.txt")
    eq(entry(bufs[1]), real .. "/old/sub/a.txt", "moved to another folder")
  end)

  -- a plan alone changes nothing: that is all there is when the rename fails
  case(function()
    local bufs = open({ "/link/a.txt", "/link/old/sub/d.txt" })
    if not bufs then
      return
    end
    local before = { api.nvim_buf_get_name(bufs[1]), api.nvim_buf_get_name(bufs[2]) }
    eq(#moved.plan(real .. "/a.txt", real .. "/b.txt"), 1, "plan: the file")
    eq(#moved.plan(real .. "/old", real .. "/new"), 1, "plan: the folder")
    eq(#moved.plan(real .. "/ol", real .. "/new"), 0, "plan: a name that only begins alike")
    eq(#moved.plan(real .. "/sub", real .. "/new"), 0, "plan: a folder of that name elsewhere")
    eq(api.nvim_buf_get_name(bufs[1]), before[1], "plan: no buffer is renamed")
    eq(api.nvim_buf_get_name(bufs[2]), before[2], "plan: nor one below the folder")
  end)

  -- unsaved changes
  case(function()
    local bufs = open({ "/link/a.txt" })
    if not bufs then
      return
    end
    edit(bufs[1], "unsaved")
    local settled = 0
    rename(real .. "/a.txt", real .. "/b.txt", function()
      settled = settled + 1
    end)
    eq(entry(bufs[1]), real .. "/b.txt", "unsaved: the new name")
    eq(text(bufs[1]), "unsaved", "unsaved: the text stays")
    ok(vim.bo[bufs[1]].modified, "unsaved: and stays unsaved")
    eq(settled, 0, "unsaved: such a buffer is not settled")
    eq(vim.fn.readfile(real .. "/b.txt")[1], "disk", "unsaved: nothing was written")
    local wrote, err = pcall(api.nvim_buf_call, bufs[1], function()
      vim.cmd("silent write")
    end)
    ok(not wrote and tostring(err):find("E13", 1, true) ~= nil, "unsaved: :w asks for the !")
  end)

  -- two buffers of one file: Neovim refuses the second one the new name (E95); where it does not, both have followed
  for _, dirty in ipairs({ 0, 1, 2, 3 }) do
    case(function()
      local bufs = open({ "/real/a.txt", "/link/a.txt" })
      if not bufs then
        return
      end
      if bufs[1] == bufs[2] then
        print("n/a  Neovim made one buffer of the two names")
        return
      end
      for i, buf in ipairs(bufs) do
        if dirty == i or dirty == 3 then
          edit(buf, "unsaved " .. i)
        end
      end
      local left, count = rename(real .. "/a.txt", real .. "/b.txt")
      local what = ("two buffers, unsaved is %d: "):format(dirty)
      eq(#left + count, 2, what .. "each one has followed or is named")
      for i, buf in ipairs(bufs) do
        local unsaved = dirty == i or dirty == 3
        eq(text(buf), unsaved and "unsaved " .. i or "disk", what .. "no text is lost")
        eq(vim.bo[buf].modified, unsaved, what .. "nor is its state")
      end
      if dirty == 1 or dirty == 2 then
        eq(entry(bufs[dirty]), real .. "/b.txt", what .. "that one has the new name")
      end
      for _, item in ipairs(left) do
        eq(entry(item.buf), real .. "/a.txt", what .. "the other one has the old one")
        eq(item.modified, dirty == 3, what .. "it is known whether it has unsaved changes")
        eq(entry_key(item.name), real .. "/a.txt", what .. "its name")
        eq(entry_key(item.to), real .. "/b.txt", what .. "the name it could not get")
        ok(
          item.text:find("buffer " .. item.buf .. " keeps the old name", 1, true),
          what .. "a line"
        )
        eq(item.text:find("unsaved", 1, true) ~= nil, dirty == 3, what .. "that says so")
      end
    end)
  end

  -- several renames in one run: a -> b -> c, and two files that change places over a third name
  case(function()
    vim.fn.writefile({ "other" }, real .. "/z.txt")
    local bufs = open({ "/link/a.txt", "/link/z.txt" })
    if not bufs then
      return
    end
    rename(real .. "/a.txt", real .. "/b.txt")
    rename(real .. "/b.txt", real .. "/c.txt")
    eq(entry(bufs[1]), real .. "/c.txt", "chain: the buffer goes all the way")
    rename(real .. "/c.txt", real .. "/parked")
    rename(real .. "/z.txt", real .. "/c.txt")
    rename(real .. "/parked", real .. "/z.txt")
    eq(entry(bufs[1]), real .. "/z.txt", "swap: the first")
    eq(entry(bufs[2]), real .. "/c.txt", "swap: the second")
    eq(text(bufs[1]) .. "," .. text(bufs[2]), "disk,other", "swap: each with its text")
  end)

  -- the caller's way to settle a buffer, and its choice of buffers
  case(function()
    local bufs = open({ "/link/a.txt", "/link/old/sub/d.txt" })
    if not bufs then
      return
    end
    local settled, current = {}, nil
    rename(real .. "/a.txt", real .. "/b.txt", function(buf)
      settled[#settled + 1] = buf
      current = api.nvim_get_current_buf()
    end)
    eq(#settled, 1, "settle: once")
    eq(settled[1], bufs[1], "settle: for the renamed one")
    eq(current, bufs[1], "settle: it runs in the buffer")

    vim.cmd.bunload(bufs[2])
    local plan = moved.plan(real .. "/old", real .. "/new")
    eq(#plan, 1, "filter: an unloaded buffer is in the plan")
    plan = vim.tbl_filter(function(item)
      return api.nvim_buf_is_loaded(item.buf)
    end, plan)
    local left, count = moved.follow(plan)
    eq(#left + count, 0, "filter: the caller took it out")
  end)

  -- a link that is renamed is not the file it leads to
  case(function()
    local bufs = open({ "/real/a.txt", "/link/old/sub/d.txt" })
    if not bufs then
      return
    end
    if uv.fs_symlink(real .. "/a.txt", real .. "/ln.txt") then
      local _, count = rename(real .. "/ln.txt", real .. "/ln2.txt")
      eq(count, 0, "a renamed link: the buffer of its target is left alone")
      eq(entry(bufs[1]), real .. "/a.txt", "a renamed link: with its name")
    else
      print("n/a  this system lets the account make no link to a file")
    end
    local _, _, planned = rename(link, root .. "/link2")
    link = root .. "/link2"
    eq(
      planned[bufs[2]],
      link .. "/old/sub/d.txt",
      "a renamed link: what was opened through it follows"
    )
    eq(planned[bufs[1]], nil, "a renamed link: what was not does not")
  end)

  -- How often the folders of the buffers are looked up, and that what was found is forgotten in time.

  ---How often `body` asked libuv to resolve a folder whose path ends in `tail`.
  local function resolved(tail, body)
    local realpath, count = uv.fs_realpath, 0
    uv.fs_realpath = function(path, ...)
      if path:gsub("\\", "/"):sub(-#tail) == tail then
        count = count + 1
      end
      return realpath(path, ...)
    end
    local ran, err = pcall(body)
    uv.fs_realpath = realpath
    assert(ran, err)
    return count
  end

  -- once for the run, however many files are renamed one after another; anew after the event loop had its turn
  case(function()
    vim.fn.writefile({ "b" }, real .. "/b.txt")
    made[1] = vim.fn.bufadd(real .. "/old/sub/d.txt")
    local function move(from, to)
      moved.plan(real .. from, real .. to)
      assert(uv.fs_rename(real .. from, real .. to))
    end
    eq(
      resolved(real .. "/old/sub", function()
        move("/a.txt", "/a2.txt")
        move("/b.txt", "/b2.txt")
      end),
      1,
      "one run: the folder of a buffer is resolved once"
    )
    vim.wait(10)
    eq(
      resolved(real .. "/old/sub", function()
        move("/a2.txt", "/a.txt")
      end),
      1,
      "the next run: and once again"
    )
  end)

  -- a folder is moved, then a file in it
  case(function()
    local bufs = open({ "/link/old/sub/d.txt" })
    if not bufs then
      return
    end
    rename(real .. "/a.txt", real .. "/b.txt")
    rename(real .. "/old", real .. "/new")
    local _, count = rename(real .. "/new/sub/d.txt", real .. "/new/sub/e.txt")
    eq(count, 1, "a file in a moved folder: its buffer follows")
    eq(entry(bufs[1]), real .. "/new/sub/e.txt", "a file in a moved folder: to the new name")
  end)

  -- a link in a folder that is moved leads nowhere under the old name: the memo must not say otherwise, neither that of
  -- the run nor the caller's
  for _, own in ipairs({ false, true }) do
    case(function()
      vim.fn.mkdir(real .. "/other", "p")
      vim.fn.writefile({ "x" }, real .. "/other/x.txt")
      made[1] = vim.fn.bufadd(real .. "/old/out/x.txt")
      local out = real .. "/old/out"
      local linked, why = uv.fs_symlink(real .. "/other", out, as_link)
      if not linked then
        print("n/a  this system lets the account make no link to a folder: " .. tostring(why))
        return
      end
      local folders = own and {} or nil
      local from, to = real .. "/other/x.txt", real .. "/other/y.txt"
      local ran, err = pcall(function()
        eq(#moved.plan(from, to, folders), 1, "through the link: the buffer is found")
        moved.plan(real .. "/old", real .. "/new", folders)
        assert(uv.fs_rename(real .. "/old", real .. "/new"))
        out = real .. "/new/out"
        eq(
          #moved.plan(from, to, folders),
          0,
          "after the folder moved, the caller's memo " .. tostring(own) .. ": not the old folder"
        )
      end)
      if not uv.fs_unlink(out) then
        uv.fs_rmdir(out)
      end
      assert(ran, err)
    end)
  end

  -- Upper and lower case: the folder is asked, not the platform. The other file system is played by stand-ins; the
  -- buffers are not loaded, so Neovim itself does not look.

  ---@param names string[]  below `real`
  ---@return integer[]|nil  nil when Neovim makes one buffer of two of them
  local function named(names)
    local bufs, seen = {}, {}
    for i, name in ipairs(names) do
      bufs[i] = vim.fn.bufadd(real .. "/" .. name)
      made[#made + 1] = bufs[i]
      if seen[bufs[i]] then
        print("n/a  Neovim makes one buffer of two names here")
        return nil
      end
      seen[bufs[i]] = true
    end
    return bufs
  end

  ---Run `body` with stand-ins for functions of libuv, on a platform that ignores case or does not.
  ---@param mac boolean
  ---@param stubs table<string, function>
  ---@param body fun()
  local function played(mac, stubs, body)
    local platform = "lib.nvim.cross.platform."
    local saved = {}
    for name, stub in pairs(stubs) do
      saved[name], uv[name] = uv[name], stub
    end
    H.with_patched(package.loaded, platform .. "is_macos", function()
      return mac
    end, function()
      local ran, err = pcall(body)
      for name, real_one in pairs(saved) do
        uv[name] = real_one
      end
      assert(ran, err)
    end)
  end

  ---Which of `bufs` are in the plan, by their place.
  local function taken(plan, bufs)
    local out = {}
    for _, item in ipairs(plan) do
      for i, buf in ipairs(bufs) do
        if item.buf == buf then
          out[#out + 1] = i
        end
      end
    end
    table.sort(out)
    return table.concat(out, ",")
  end

  -- a volume of macOS that knows the case: `A.TXT` is another file
  case(function()
    local bufs = named({ "a.txt", "A.TXT", "old/x.md", "OLD/x.md" })
    if not bufs then
      return
    end
    local lstat, asked = uv.fs_lstat, {}
    played(true, {
      fs_lstat = function(path)
        asked[#asked + 1] = path
        local name = vim.fs.basename(path)
        if name ~= name:lower() then
          return nil, "ENOENT: no such file or directory: " .. path, "ENOENT"
        end
        return lstat(path)
      end,
    }, function()
      eq(taken(moved.plan(real .. "/a.txt", real .. "/b.txt"), bufs), "1", "mac, a file: that one")
      eq(#asked, 2, "mac: the folder is asked once: " .. table.concat(asked, " "))
      eq(taken(moved.plan(real .. "/old", real .. "/new"), bufs), "3", "mac, a folder: that one")
    end)
  end)

  -- a drive mounted on Linux that ignores the case: `A.TXT` is the same file
  local function find(path)
    local out = path:sub(1, #real)
    for part in path:sub(#real + 1):gmatch("[^/]+") do
      for entry_name in vim.fs.dir(out) do
        if entry_name:lower() == part:lower() then
          part = entry_name
          break
        end
      end
      out = out .. "/" .. part
    end
    return out
  end
  local lstat, stat = uv.fs_lstat, uv.fs_stat
  local function blind(look)
    return function(path, ...)
      return look(path:sub(1, #real) == real and find(path) or path, ...)
    end
  end
  case(function()
    vim.fn.writefile({ "in" }, real .. "/old/a.txt")
    local bufs = named({ "a.txt", "A.TXT", "old/sub/d.txt", "OLD/SUB/d.txt", "old/a.txt" })
    if not bufs then
      return
    end
    local asked = {}
    local look = blind(lstat)
    played(false, {
      fs_stat = blind(stat),
      -- the drive answers every question in either spelling, not only the two above
      fs_realpath = blind(uv.fs_realpath),
      fs_scandir = blind(uv.fs_scandir),
      fs_lstat = function(path)
        asked[#asked + 1] = path
        return look(path)
      end,
    }, function()
      local plan = moved.plan(real .. "/a.txt", real .. "/b.txt")
      eq(taken(plan, bufs), "1,2", "mounted, a file: both spellings")
      eq(#asked, 2, "mounted: the folder is asked once: " .. table.concat(asked, " "))
      plan = moved.plan(real .. "/old", real .. "/new")
      eq(taken(plan, bufs), "3,4,5", "mounted, a folder: both spellings")
      eq(
        taken(moved.plan(real .. "/old/sub/d.txt", real .. "/old/sub/e.txt"), bufs),
        "3,4",
        "mounted, a file: the folder in another spelling"
      )
    end)
    -- above the drive the case counts: the folder in the other spelling is another one
    played(false, {
      fs_lstat = blind(lstat),
      fs_stat = function(path)
        if path:find("/OLD", 1, true) then
          return nil, "ENOENT: no such file or directory: " .. path, "ENOENT"
        end
        return stat(path)
      end,
    }, function()
      -- another drive than the one above, but the same turn of the event loop: a memo of its own, or the folders
      -- resolved there answer here
      eq(
        taken(moved.plan(real .. "/old/sub/d.txt", real .. "/old/sub/e.txt", {}), bufs),
        "3",
        "mounted: a file of that name on another drive stays"
      )
    end)
  end)

  -- it does not become clear: the platform decides
  case(function()
    vim.fn.writefile({ "one" }, real .. "/1.2")
    local bufs = named({ "a.txt", "A.TXT" })
    if not bufs then
      return
    end
    local function denied(path)
      return nil, "EACCES: permission denied: " .. path, "EACCES"
    end
    for _, mac in ipairs({ true, false }) do
      local want = (mac or require("lib.nvim.cross.platform.is_windows")()) and "1,2" or "1"
      played(mac, { fs_lstat = denied }, function()
        local plan = moved.plan(real .. "/a.txt", real .. "/b.txt")
        eq(taken(plan, bufs), want, "not clear, as on macOS is " .. tostring(mac))
      end)
    end
    -- nothing to turn round: no question
    local asked = 0
    played(false, {
      fs_lstat = function(...)
        asked = asked + 1
        return lstat(...)
      end,
    }, function()
      moved.plan(real .. "/1.2", real .. "/1.3")
    end)
    eq(asked, 0, "a name without letters: nothing is asked")
  end)

  -- a path on another computer is compared by its text
  case(function()
    local looks, originals = {}, {}
    for _, name in ipairs({ "fs_realpath", "fs_lstat", "fs_stat", "fs_scandir" }) do
      local original = uv[name]
      originals[name] = original
      uv[name] = function(path, ...)
        looks[#looks + 1] = path
        return original(path, ...)
      end
    end
    local ran, err = pcall(moved.plan, "//lib-spec.invalid/share/a", "//lib-spec.invalid/share/b")
    for name, original in pairs(originals) do
      uv[name] = original
    end
    ok(ran, "a share: " .. tostring(err))
    for _, path in ipairs(looks) do
      eq(path:find("lib-spec.invalid", 1, true), nil, "a share: it is not looked at")
    end
  end)
end
