-- TESTS/trash_restore_spec.lua — lib.nvim.fs.trash.restore_blocking
--
-- Windows: a real round trip through the recycle bin (a uniquely named file is trashed and
-- restored at once), only with LIB_REAL_TRASH=1: nothing sets it by itself. Linux: an XDG trash directory
-- under a temp dir. macOS: only the documented "unsupported" answer.

return function(H)
  local eq, ok = H.eq, H.ok
  local trash = require("lib.nvim.fs.trash")
  local is_windows = require("lib.nvim.cross.platform.is_windows")()
  local is_wsl = require("lib.nvim.cross.platform.is_wsl")()
  local is_macos = require("lib.nvim.cross.platform.is_macos")()

  eq(type(trash.restore_blocking), "function", "restore_blocking exists")
  eq(type(trash.restore), "function", "restore exists")

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local function make(name, text)
    local path = dir .. "/" .. name
    vim.fn.writefile({ text }, path)
    return path
  end

  if is_windows and not is_wsl and vim.env.LIB_REAL_TRASH ~= "1" then
    print("n/a  trash_restore on Windows uses the real recycle bin: set LIB_REAL_TRASH=1")
  elseif is_windows and not is_wsl then
    local f = make("lib_trash_restore_" .. vim.fn.getpid() .. "_" .. os.time() .. ".txt", "payload")
    local t_ok, t_err = trash.trash_blocking(f)
    ok(t_ok, "trash_blocking: " .. tostring(t_err))
    eq(vim.uv.fs_stat(f), nil, "trashed: the file is gone")

    local r_ok, r_err = trash.restore_blocking(f)
    ok(r_ok, "restore_blocking: " .. tostring(r_err))
    eq(vim.fn.readfile(f)[1], "payload", "restored with its content")

    local again, err = trash.restore_blocking(f)
    eq(again, false, "restore: an existing destination is refused")
    ok(tostring(err):find("exists"), "restore: the error says why: " .. tostring(err))

    local gone, err2 = trash.restore_blocking(dir .. "/never_trashed_" .. os.time() .. ".txt")
    eq(gone, false, "restore: a file that was never trashed")
    ok(tostring(err2):find("recycle bin"), "restore: the error names the bin: " .. tostring(err2))

    -- async form
    local g =
      make("lib_trash_restore_async_" .. vim.fn.getpid() .. "_" .. os.time() .. ".txt", "async")
    ok(trash.trash_blocking(g), "trash for the async case")
    local done, res_ok
    trash.restore(g, function(o)
      done, res_ok = true, o
    end)
    vim.wait(20000, function()
      return done
    end, 50)
    ok(done and res_ok, "restore (async) calls back with ok")
    eq(vim.fn.readfile(g)[1], "async", "restore (async): content back")

    -- an 8.3 short folder name (what tempname() gives under C:\Users\RUNNER~1):
    -- the bin records the long form, restore must still find the entry
    local long = dir .. "/a_folder_name_longer_than_eight"
    vim.fn.mkdir(long, "p")
    -- Neovim has no `:8` modifier; the short name comes from the file system object.
    -- A volume without 8.3 names (8dot3name disabled, ReFS) has nothing to check.
    local res = vim
      .system({
        "powershell",
        "-NoProfile",
        "-NonInteractive",
        "-Command",
        "(New-Object -ComObject Scripting.FileSystemObject).GetFolder('"
          .. long:gsub("'", "''")
          .. "').ShortPath",
      }, { text = true })
      :wait()
    local short = vim.trim(res and res.stdout or "")
    if res and res.code == 0 and short:find("~", 1, true) then
      local s = short
        .. "/lib_trash_restore_short_"
        .. vim.fn.getpid()
        .. "_"
        .. os.time()
        .. ".txt"
      vim.fn.writefile({ "short" }, s)
      ok(trash.trash_blocking(s), "trash through a short folder name")
      local s_ok, s_err = trash.restore_blocking(s)
      ok(s_ok, "restore_blocking through a short folder name: " .. tostring(s_err))
      eq(vim.fn.readfile(s)[1], "short", "restored through a short folder name")
    end
  elseif is_macos then
    local r, err = trash.restore_blocking(dir .. "/x")
    eq(r, false, "macOS: restore is unsupported")
    eq(err, "unsupported platform", "macOS: the documented answer")
  else
    local base = vim.fn.tempname()
    local saved = vim.env.XDG_DATA_HOME
    vim.env.XDG_DATA_HOME = base
    vim.fn.mkdir(base .. "/Trash/files", "p")
    vim.fn.mkdir(base .. "/Trash/info", "p")
    local f = dir .. "/restore me.txt"
    -- as `gio trash` writes it: payload in files/, percent-encoded Path in info/
    vim.fn.writefile({ "old" }, base .. "/Trash/files/restore me.txt")
    vim.fn.writefile({
      "[Trash Info]",
      "Path=" .. dir .. "/restore%20me.txt",
      "DeletionDate=2026-01-01T10:00:00",
    }, base .. "/Trash/info/restore me.txt.trashinfo")
    vim.fn.writefile({ "new" }, base .. "/Trash/files/restore me.2.txt")
    vim.fn.writefile({
      "[Trash Info]",
      "Path=" .. dir .. "/restore%20me.txt",
      "DeletionDate=2026-02-01T10:00:00",
    }, base .. "/Trash/info/restore me.2.txt.trashinfo")

    -- a dangling symlink at the destination counts as taken: `fs_stat` sees nothing there, and
    -- `fs_rename` would silently replace the link
    local link_ok = vim.uv.fs_symlink(dir .. "/no such target", f)
    if link_ok then
      local l_ok, l_err = trash.restore_blocking(f)
      eq(l_ok, false, "xdg restore: a dangling symlink at the destination is refused")
      ok(tostring(l_err):find("exists"), "xdg restore: ...as existing: " .. tostring(l_err))
      eq(vim.uv.fs_readlink(f), dir .. "/no such target", "xdg restore: the symlink is left alone")
      ok(
        vim.uv.fs_stat(base .. "/Trash/files/restore me.2.txt"),
        "xdg restore: the trashed file stays in the trash"
      )
      vim.uv.fs_unlink(f)
    end

    -- `$NAME` in a file name is no variable: the entry of the file it would expand to is another file's
    vim.env.LIB_TRASH_SPEC = "restore me"
    local d_ok = trash.restore_blocking(dir .. "/$LIB_TRASH_SPEC.txt")
    vim.env.LIB_TRASH_SPEC = nil
    eq(d_ok, false, "xdg restore: a name with a $ does not match the expanded one")
    ok(
      vim.uv.fs_stat(base .. "/Trash/files/restore me.2.txt"),
      "xdg restore: ... whose file stays in the trash"
    )

    -- a file that turns up between the look at the destination and the move is not replaced
    local real_lstat, appeared = vim.uv.fs_lstat, false
    H.with_patched(vim.uv, "fs_lstat", function(p, ...)
      local st, err, code = real_lstat(p, ...)
      if p == f and not appeared then
        appeared = true
        vim.fn.writefile({ "late" }, f)
      end
      return st, err, code
    end, function()
      local w_ok, w_err = trash.restore_blocking(f)
      eq(w_ok, false, "xdg restore: a destination that turns up late is refused")
      ok(tostring(w_err):find("exists"), "xdg restore: ...as existing: " .. tostring(w_err))
    end)
    eq(vim.fn.readfile(f)[1], "late", "xdg restore: ...and keeps what it holds")
    ok(
      vim.uv.fs_stat(base .. "/Trash/files/restore me.2.txt"),
      "xdg restore: ...while the trashed file stays in the trash"
    )
    vim.uv.fs_unlink(f)

    local r_ok, r_err = trash.restore_blocking(f)
    vim.env.XDG_DATA_HOME = saved
    ok(r_ok, "xdg restore: " .. tostring(r_err))
    eq(vim.fn.readfile(f)[1], "new", "xdg restore: the newest deletion wins")
    eq(
      vim.uv.fs_stat(base .. "/Trash/info/restore me.2.txt.trashinfo"),
      nil,
      "xdg restore: info removed"
    )
    vim.fn.delete(base, "rf")

    -- Neither gio nor trash-put: the fallback must not replace an earlier trashed file of the same name.
    local none = dir .. "/no tools"
    vim.fn.mkdir(none, "p")
    vim.fn.mkdir(dir .. "/a/sub", "p")
    vim.fn.mkdir(dir .. "/b", "p")
    local files = base .. "/Trash/files/"
    local first, second, third = dir .. "/a/x.txt", dir .. "/b/x.txt", dir .. "/x.txt"
    vim.fn.writefile({ "first" }, first)
    vim.fn.writefile({ "second" }, second)
    vim.fn.writefile({ "third" }, third)
    H.with_patched(vim.env, "XDG_DATA_HOME", base, function()
      H.with_patched(vim.env, "PATH", none, function()
        ok(trash.trash_blocking(first), "fallback: first file")
        ok(trash.trash_blocking(second), "fallback: second file of the same name")
        local done
        trash.trash(third, function(o)
          done = o
        end)
        vim.wait(5000, function()
          return done ~= nil
        end, 5)
        eq(done, true, "fallback (async): third file of the same name")
      end)
    end)
    eq(vim.fn.readfile(files .. "x.txt")[1], "first", "fallback: the first file is still there")
    eq(vim.fn.readfile(files .. "x.2.txt")[1], "second", "fallback: the second got a free name")
    eq(vim.fn.readfile(files .. "x.3.txt")[1], "third", "fallback: and so did the third")
    H.with_patched(vim.env, "XDG_DATA_HOME", base, function()
      H.with_patched(vim.env, "PATH", none, function()
        local s_ok, s_err = trash.trash_blocking(dir .. "/a/sub/")
        ok(s_ok, "fallback: a folder with a trailing slash: " .. tostring(s_err))
      end)
    end)
    eq(vim.fn.isdirectory(files .. "sub"), 1, "fallback: the folder is in the trash")
    vim.fn.delete(base, "rf")
  end

  -- Linux: a broken entry in the trash is passed over, and does not stand in the way of a whole one.
  if not is_windows and not is_macos then
    local base = dir .. "/broken_xdg"
    local info, files = base .. "/Trash/info/", base .. "/Trash/files/"
    vim.fn.mkdir(info, "p")
    vim.fn.mkdir(files, "p")
    local orig = dir .. "/lost.txt"
    vim.fn.writefile({ "the copy" }, files .. "lost.txt")
    vim.fn.writefile(
      { "[Trash Info]", "Path=" .. orig, "DeletionDate=2026-01-01T00:00:00" },
      info .. "lost.txt.trashinfo"
    )
    -- newer, but its file is gone; and one nobody may read (root may)
    vim.fn.writefile(
      { "[Trash Info]", "Path=" .. orig, "DeletionDate=2026-02-01T00:00:00" },
      info .. "lost.2.txt.trashinfo"
    )
    vim.fn.writefile({ "[Trash Info]" }, info .. "other.trashinfo")
    vim.uv.fs_chmod(info .. "other.trashinfo", 0)
    H.with_patched(vim.env, "XDG_DATA_HOME", base, function()
      local r_ok, r_err = trash.restore_blocking(orig)
      ok(r_ok, "restore beside broken entries: " .. tostring(r_err))
    end)
    eq(H.read_lines(orig)[1], "the copy", "... the copy that is there is restored")
    vim.fn.delete(orig)

    -- the fallback does not take the name of a note that is still there
    local other = make("lost.2.txt", "another file")
    vim.fn.mkdir(base .. "/none")
    H.with_patched(vim.env, "XDG_DATA_HOME", base, function()
      H.with_patched(vim.env, "PATH", base .. "/none", function()
        ok(trash.trash_blocking(other), "fallback beside a note: trashed")
        eq(trash.restore_blocking(orig), false, "... and no other file is restored for it")
      end)
    end)
    eq(vim.uv.fs_lstat(orig), nil, "... nothing at the place of the other file")
  end

  -- The answer comes on the main loop, where the caller may touch buffers (`vim.notify` as in the README).
  -- A stand-in for the program: nothing is started, and nothing reaches a real trash.
  do
    local run = require("lib.nvim.cross.run")
    local commands = {}
    ---@param code integer
    local function answers(code)
      return function(cmd, cb)
        commands[#commands + 1] = cmd
        local timer = assert(vim.uv.new_timer())
        timer:start(0, 0, function()
          timer:close()
          cb(code == 0, { code = code, signal = 0, stdout = "", stderr = code == 0 and "" or "no" })
        end)
      end
    end
    ---@param name string
    ---@param code integer
    ---@param call fun(cb: fun(ok: boolean, err: string|nil))
    local function on_main_loop(name, code, call)
      local got
      H.with_patched(run, "run", answers(code), function()
        call(function(o, e)
          got = { ok = o, err = e, fast = vim.in_fast_event() }
        end)
      end)
      vim.wait(5000, function()
        return got ~= nil
      end, 5)
      ok(got, name .. ": answers")
      eq(got.fast, false, name .. ": on the main loop")
      eq(got.ok, code == 0, name .. ": ok")
      eq(got.err, code ~= 0 and "no" or nil, name .. ": the reason")
    end
    if not is_windows and not is_macos then
      H.with_patched(vim.fn, "executable", function(name)
        return name == "gio" and 1 or 0
      end, function()
        for _, code in ipairs({ 0, 1 }) do
          on_main_loop("trash", code, function(cb)
            trash.trash(dir .. "/x", cb)
          end)
        end
      end)
    elseif is_windows and not is_wsl then
      on_main_loop("restore", 0, function(cb)
        trash.restore(dir .. "/x", cb)
      end)
    end
  end

  vim.fn.delete(dir, "rf")
end
