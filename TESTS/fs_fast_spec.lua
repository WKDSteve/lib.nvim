-- TESTS/fs_fast_spec.lua — lib.nvim.fs.helper (which program, from which mode) and lib.nvim.fs.fast:
-- the options of a listing in every tier this machine has (Lua always, fd/rg when installed, the
-- helper when a program is there), the same files from every tier, a folder's size, a watch that
-- reports the folder of a change, and a helper that ends handing its listing on without a path twice.
--
-- The program: $LIB_FS_HELPER_TEST, else filetree.nvim's helper build next to this repository
-- (../filetree.nvim/helper/target/release/). Without one the helper cases are skipped (the lib CI
-- builds no Rust); filetree.nvim's own CI runs them through its native_helper_spec.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop

  local helper = require("lib.nvim.fs.helper")
  local fast = require("lib.nvim.fs.fast")

  -- ── a helper that is alive and says nothing ────────────────────────────────
  do
    local handler, dropped
    local limit = fast.HELPER_SILENCE_MS
    fast.HELPER_SILENCE_MS = 200
    H.with_patched(helper, "request", function(_, _, on_answer)
      handler = on_answer
      return 7
    end, function()
      H.with_patched(helper, "drop", function(gen, method)
        dropped = { gen, method }
      end, function()
        local function walk_of()
          local seen = { files = {}, ends = {} }
          fast.list(".", { tier = "helper" }, function(paths)
            vim.list_extend(seen.files, paths)
          end, function(done_ok)
            seen.ends[#seen.ends + 1] = done_ok
          end)
          return seen
        end
        local function wait(seen)
          vim.wait(2000, function()
            return #seen.ends > 0
          end, 10)
          vim.wait(300)
        end

        local mute = walk_of()
        wait(mute)
        eq(
          table.concat(vim.tbl_map(tostring, mute.ends), ","),
          "false",
          "mute helper: the walk ends with an error, once"
        )
        eq(dropped and dropped[1], 7, "mute helper: the request is dropped")
        eq(dropped and dropped[2], "cancel", "mute helper: and the program is told to stop it")

        -- the main loop was blocked: the timer runs out before the answer that waits is read
        local blocked = walk_of()
        local answer = assert(uv.new_timer())
        answer:start(300, 0, function()
          answer:close()
          vim.schedule(function()
            handler("files", { "late" })
          end)
        end)
        uv.sleep(500)
        vim.wait(150)
        eq(#blocked.ends, 0, "blocked editor: a waiting answer counts, the walk goes on")
        eq(#blocked.files, 1, "blocked editor: and its files arrive")
        handler("done", { ok = true })
        wait(blocked)
        eq(tostring(blocked.ends[1]), "true", "blocked editor: ends well")

        local slow = walk_of()
        for i = 1, 4 do
          vim.wait(100)
          handler("files", { "f" .. i })
        end
        eq(#slow.ends, 0, "slow helper: every answer starts the silence anew")
        handler("done", { ok = true })
        wait(slow)
        eq(
          table.concat(vim.tbl_map(tostring, slow.ends), ","),
          "true",
          "slow helper: ends once, well"
        )
        eq(#slow.files, 4, "slow helper: nothing is lost")
      end)
    end)
    fast.HELPER_SILENCE_MS = limit
  end

  -- ── which program, from which mode ─────────────────────────────────────────
  -- as on any other machine; the workstation rule is set where it is meant (below and in
  -- fs_helper_workstation_spec.lua)
  H.with_patched(vim.env, "NVIM_MACHINE_ROLE", nil, function()
    helper.configure(false)
    local exe, why = helper.find()
    eq(exe, nil, "mode false: no program")
    ok(why and why:find("off", 1, true) ~= nil, "mode false: says it is off")
    eq(helper.request("walk", ".", function() end), nil, "mode false: a request is not taken")

    do
      local lines = {}
      local function say(kind)
        return function(msg)
          lines[#lines + 1] = kind .. " " .. msg
        end
      end
      helper.health(say("ok"), say("info"), say("warn"))
      ok(lines[1] and lines[1]:find("^info file helper: ") ~= nil, "health: default label")
      lines = {}
      helper.health(say("ok"), say("info"), say("warn"), "native")
      ok(lines[1] and lines[1]:find("^info native: ") ~= nil, "health: a caller's own label")
    end

    helper.configure(nil)
    helper.set_mode_provider(function()
      return "/no/such/filetree-helper"
    end)
    local _, why_path = helper.find()
    ok(
      why_path and why_path:find("no program", 1, true) ~= nil,
      "a provider's path that is not there: none"
    )
    helper.set_mode_provider(function()
      return nil
    end)
    vim.g.lib_fs_helper = false
    eq(helper.mode(), false, "a provider without an answer: vim.g.lib_fs_helper decides")
    vim.g.lib_fs_helper = nil
    eq(helper.mode(), "auto", "nothing set: auto")
    helper.set_mode_provider(nil)
    ok(
      helper.default_path():find(helper.install_dir(), 1, true) == 1
        and helper.install_dir():find("filetree%-helper$") ~= nil,
      "auto looks below stdpath('data')/filetree-helper"
    )
    vim.env.NVIM_MACHINE_ROLE = "Workstation"
    helper.configure(nil)
    local _, why_ws = helper.find()
    ok(why_ws and why_ws:find("workstation", 1, true) ~= nil, "auto on the workstation: never")
  end)
  helper.configure(false)

  -- ── a fixture ──────────────────────────────────────────────────────────────
  local tmp =
    fast.norm(tostring(uv.fs_realpath(vim.fn.tempname():match("^(.*)[/\\]")) or vim.fn.tempname()))
  local root = ("%s/lib_fast_%d"):format(tmp, uv.hrtime() % 1e9)
  local function mkfile(rel, text)
    local path = root .. "/" .. rel
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    vim.fn.writefile({ text or "x" }, path, "b")
  end
  for _, rel in ipairs({
    "a.txt",
    "b.log",
    "sub/c.txt",
    "sub/deep/d.txt",
    "sub/deep/e.log",
    ".hidden/f.txt",
    ".top",
    "node_modules/pkg/g.js",
    "build/h.o",
    ".git/HEAD",
  }) do
    mkfile(rel)
  end

  local function rel(paths)
    local out = {}
    for _, p in ipairs(paths) do
      out[#out + 1] = fast.norm(p):sub(#root + 2)
    end
    table.sort(out)
    return table.concat(out, ",")
  end

  ---@return string listed, boolean|nil ok
  local function listed(opts)
    local got, done
    fast.list_all(root, opts, function(paths, success)
      got, done = paths, success
    end)
    vim.wait(10000, function()
      return done ~= nil
    end, 5)
    return rel(got or {}), done
  end

  -- ── the Lua walk ───────────────────────────────────────────────────────────
  local all =
    ".hidden/f.txt,.top,a.txt,b.log,build/h.o,node_modules/pkg/g.js,sub/c.txt,sub/deep/d.txt,sub/deep/e.log"
  local got, done = listed({ tier = "lua", ignore = "none" })
  eq(got, all, "lua, ignore none: everything but .git")
  eq(done, true, "lua: says it is done")
  eq(
    (listed({ tier = "lua" })),
    ".hidden/f.txt,.top,a.txt,b.log,sub/c.txt,sub/deep/d.txt,sub/deep/e.log",
    "lua, gitignore: the folders of the ignore list instead"
  )
  eq(
    (listed({ tier = "lua", ignore = "names", names = { "sub" } })),
    ".hidden/f.txt,.top,a.txt,b.log,build/h.o,node_modules/pkg/g.js",
    "lua, names: only the given folders"
  )
  eq(
    (listed({ tier = "lua", ignore = "none", hidden = false })),
    "a.txt,b.log,build/h.o,node_modules/pkg/g.js,sub/c.txt,sub/deep/d.txt,sub/deep/e.log",
    "lua, hidden false: no dot entries"
  )
  eq(
    (listed({ tier = "lua", ignore = "none", exclude = { "*.log", "node_modules" } })),
    ".hidden/f.txt,.top,a.txt,build/h.o,sub/c.txt,sub/deep/d.txt",
    "lua, exclude: globs on the name at any depth"
  )
  eq(
    (listed({ tier = "lua", ignore = "none", max_depth = 2 })),
    ".hidden/f.txt,.top,a.txt,b.log,build/h.o,sub/c.txt",
    "lua, max_depth 2: as fd counts it"
  )
  eq(
    (
      listed({
        tier = "lua",
        skip = function(name)
          return name == "sub"
        end,
      })
    ),
    ".hidden/f.txt,.top,a.txt,b.log,build/h.o,node_modules/pkg/g.js",
    "lua, skip: replaces the names for gitignore"
  )

  -- a link to a folder: not followed, unless asked; a loop is entered once
  local outside = root .. "_outside"
  vim.fn.mkdir(outside, "p")
  vim.fn.writefile({ "t" }, outside .. "/t.txt", "b")
  local linked = pcall(uv.fs_symlink, outside, root .. "/link", { dir = true, junction = true })
    and uv.fs_lstat(root .. "/link") ~= nil
  if linked then
    pcall(uv.fs_symlink, root, outside .. "/back", { dir = true, junction = true })
    local plain = listed({ tier = "lua", ignore = "none" })
    eq(plain, all, "lua: a link to a folder is not followed")
    local followed = listed({ tier = "lua", ignore = "none", follow = true })
    ok(followed:find("link/t.txt", 1, true) ~= nil, "lua, follow: walks into the linked folder")
    ok(
      select(2, followed:gsub("a%.txt", "")) == 1,
      "lua, follow: a loop back to the root is entered once"
    )
    os.remove(outside .. "/back")
    vim.fn.delete(outside .. "/back", "d")
    os.remove(root .. "/link")
    vim.fn.delete(root .. "/link", "d")
  else
    H.skipped("links", "no symlink or junction allowed here")
  end

  -- ── a folder without files, and one that is not there ──────────────────────
  local bare = root .. "_bare"
  vim.fn.mkdir(bare, "p")
  for _, tier in ipairs({ "lua", "fd", "rg" }) do
    if
      tier == "lua"
      or vim.fn.executable(tier) == 1
      or tier == "fd" and vim.fn.executable("fdfind") == 1
    then
      for dir, want in pairs({ [bare] = true, [root .. "_missing"] = false }) do
        local paths, listed_ok
        fast.list_all(dir, { tier = tier, ignore = "none" }, function(all_paths, all_ok)
          paths, listed_ok = all_paths, all_ok
        end)
        vim.wait(10000, function()
          return paths ~= nil
        end, 5)
        eq(#(paths or { "none" }), 0, tier .. ": no files")
        eq(
          listed_ok,
          want,
          tier .. (want and ": an empty folder is a listing" or ": no folder is none")
        )
      end
    end
  end
  vim.fn.delete(bare, "d")

  -- ── the tools give what the walk gives ─────────────────────────────────────
  for _, tier in ipairs({ "fd", "rg" }) do
    local tool = tier == "fd"
        and (vim.fn.executable("fd") == 1 and "fd" or vim.fn.executable("fdfind") == 1 and "fdfind")
      or (vim.fn.executable("rg") == 1 and "rg")
    if tool then
      for _, case in ipairs({
        { ignore = "none" },
        { ignore = "none", hidden = false },
        { ignore = "none", exclude = { "*.log", "node_modules" } },
        { ignore = "none", max_depth = 2 },
        { ignore = "names", names = { "sub", "build" } },
      }) do
        local by_lua = listed(vim.tbl_extend("force", case, { tier = "lua" }))
        local by_tool, tool_done = listed(vim.tbl_extend("force", case, { tier = tier }))
        eq(
          by_tool,
          by_lua,
          ("%s lists what the walk lists: %s"):format(
            tier,
            vim.inspect(case, { newline = " ", indent = "" })
          )
        )
        eq(tool_done, true, tier .. " says it is done")
      end
    else
      H.skipped(tier, "not installed")
    end
  end
  local cmd = fast.command(
    "fd",
    "fd",
    root,
    { hidden = false, ignore = "names", names = { "x" }, max_depth = 3 }
  )
  local line = table.concat(cmd, " ")
  ok(
    not line:find("--hidden", 1, true)
      and line:find("--no-ignore", 1, true)
      and line:find("--exclude x", 1, true)
      and line:find("--max-depth 3", 1, true),
    "fd command: the options become fd's switches"
  )

  -- Windows, Neovim up to 0.11: a program of the open project is not the tool
  do
    local windows = package.loaded["lib.nvim.cross.platform.is_windows"]
    package.loaded["lib.nvim.cross.platform.is_windows"] = function()
      return true
    end
    package.loaded["lib.nvim.fs.fast"] = nil -- (no program resolved yet)
    local fresh = require("lib.nvim.fs.fast")
    local here = true
    local tiers = {}
    local at_root
    H.with_patched(vim.fn, "executable", function(name)
      return name == "rg" and 1 or 0
    end, function()
      H.with_patched(vim.fn, "exepath", function(name)
        return (here and uv.cwd() or "/tools") .. "/" .. name .. ".exe"
      end, function()
        tiers[1] = fresh.tier()
        here = false
        tiers[2] = fresh.tier()
      end)
      -- the root of a drive as the current directory
      H.with_patched(uv, "cwd", function()
        return "E:/"
      end, function()
        H.with_patched(vim.fn, "exepath", function(name)
          return "E:/" .. name .. ".exe"
        end, function()
          package.loaded["lib.nvim.fs.fast"] = nil
          at_root = require("lib.nvim.fs.fast").tier()
        end)
      end)
    end)
    package.loaded["lib.nvim.fs.fast"] = fast
    package.loaded["lib.nvim.cross.platform.is_windows"] = windows
    eq(tiers[1], "lua", "Windows: an rg.exe in the current directory is not started")
    eq(tiers[2], "rg", "Windows: the one on PATH is")
    eq(
      at_root,
      "lua",
      "Windows: ... nor is one in the root of the drive, when that is the directory"
    )
  end

  -- a relative root may start with a dash: it is a folder, not a switch
  for _, tier in ipairs({ "fd", "rg" }) do
    local dashed = fast.command(tier, tier, "-odd", {})
    local at = #dashed - (tier == "fd" and 2 or 1)
    eq(dashed[at], "--", tier .. " command: the switches end before the root")
    eq(dashed[#dashed], "-odd", tier .. " command: the root is the last word")
  end

  -- the paths are absolute, whichever way they were found
  do
    local base = root .. "_relative"
    vim.fn.mkdir(base .. "/-odd", "p")
    vim.fn.writefile({ "x" }, base .. "/-odd/$HOME.md")
    local cwd = assert(uv.cwd())
    vim.cmd.cd(vim.fn.fnameescape(base))
    local want = fast.norm(assert(uv.cwd())) .. "/-odd/$HOME.md"
    for _, tier in ipairs({ "lua", "fd", "rg" }) do
      for _, dir in ipairs({ "-odd", "./-odd", "-odd/../-odd" }) do
        local paths
        fast.list_all(dir, { tier = tier, ignore = "none" }, function(found)
          paths = found
        end)
        vim.wait(10000, function()
          return paths ~= nil
        end, 5)
        eq(table.concat(paths or {}, "|"), want, tier .. ": absolute paths for " .. dir)
      end
    end
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    vim.fn.delete(base, "rf")
  end

  -- a cancelled listing calls nothing more
  do
    local calls = 0
    local cancel = fast.list(root, { tier = "lua", ignore = "none" }, function()
      calls = calls + 1
    end, function()
      calls = calls + 1
    end)
    cancel()
    vim.wait(200, function()
      return false
    end)
    eq(calls, 0, "a cancelled listing calls nothing")
  end

  -- ── size ───────────────────────────────────────────────────────────────────
  do
    local bytes, files, tier
    fast.size(root, function(b, f, t)
      bytes, files, tier = b, f, t
    end, { tier = "lua" })
    vim.wait(5000, function()
      return tier ~= nil
    end, 5)
    eq(files, 10, "size: every file, .git and ignored ones too")
    eq(tier, "lua", "size: the Lua walk without a helper")
    ok(type(bytes) == "number" and bytes >= 10, "size: the bytes add up")
    local none
    fast.size(root .. "/nothing_here", function(b)
      none = b == nil and "nil" or b
    end, { tier = "lua" })
    vim.wait(2000, function()
      return none ~= nil
    end, 5)
    eq(none, "nil", "size of a folder that is not there: nil")
  end

  -- ── watch (libuv) ──────────────────────────────────────────────────────────
  do
    local seen = {}
    local w = fast.watch(root, { tier = "libuv", debounce_ms = 50 }, function(dirs)
      for _, d in ipairs(dirs) do
        seen[d] = true
      end
    end)
    eq(w.tier(), "libuv", "watch: libuv without a helper")
    ok(w.handles() >= 1, "watch: holds a handle")
    -- a backend may need a moment before it delivers (FSEvents): write until it is seen
    local target = root .. "/sub/deep"
    local n = 0
    vim.wait(8000, function()
      n = n + 1
      if n % 20 == 1 then
        vim.fn.writefile({ tostring(n) }, target .. "/new.txt", "b")
      end
      return seen[target] == true
    end, 25)
    ok(seen[target], "watch: the folder of a change deep down is reported")
    if uv.os_uname().sysname == "Linux" then
      ok(w.handles() >= 3, "watch on Linux: one handle per folder")
    end
    -- Linux: a folder that is deleted and made again (a build folder, a branch switched) is watched again
    if uv.os_uname().sysname == "Linux" then
      local again = root .. "/again"
      local before = w.handles()
      vim.fn.mkdir(again .. "/deep", "p")
      vim.wait(5000, function()
        return w.handles() == before + 2
      end, 10)
      eq(w.handles(), before + 2, "watch: new folders are watched")
      vim.fn.delete(again, "rf")
      vim.wait(5000, function()
        return w.handles() == before
      end, 10)
      eq(w.handles(), before, "watch: the handles of a deleted folder are given back")
      vim.fn.mkdir(again, "p")
      vim.wait(5000, function()
        return w.handles() == before + 1
      end, 10)
      -- (the quiet after the last event, so that what follows is seen for itself)
      vim.wait(200)
      seen = {}
      vim.fn.writefile({ "x" }, again .. "/file.txt", "b")
      vim.wait(5000, function()
        return seen[again] == true
      end, 10)
      ok(seen[again], "watch: a folder made again is watched")
      vim.fn.delete(again, "rf")
    end
    w.stop()
    w.stop()
    os.remove(target .. "/new.txt")
  end

  -- Windows: libuv before Neovim 0.13 reports a deleted root without a pause, and the editor hangs. The events of the
  -- real handle are counted and capped, so that a failure is a red check and not a hang.
  if vim.fn.has("win32") == 1 then
    local gone = root .. "-gone"
    vim.fn.mkdir(gone, "p")
    local real, events, reported = uv.new_fs_event, 0, {}
    uv.new_fs_event = function()
      local handle = assert(real())
      return {
        start = function(_, path, flags, cb)
          return handle:start(path, flags, function(...)
            events = events + 1
            if events >= 500 then
              handle:stop()
            end
            cb(...)
          end)
        end,
        stop = function()
          return handle:stop()
        end,
        close = function()
          return handle:close()
        end,
        is_closing = function()
          return handle:is_closing()
        end,
      }
    end
    local started, w = pcall(fast.watch, gone, { tier = "libuv", debounce_ms = 20 }, function(dirs)
      vim.list_extend(reported, dirs)
    end)
    uv.new_fs_event = real
    assert(started, w)
    vim.wait(100)
    vim.fn.delete(gone, "rf")
    vim.wait(500, function()
      return events >= 500
    end, 10)
    ok(events < 100, "watch: a deleted root is not reported without end, got " .. events)
    eq(w.handles(), 0, "watch: ... its handle is given back")
    ok(
      vim.tbl_contains(reported, fast.norm(gone)),
      "watch: ... and the root is reported as changed"
    )
    w.stop()
  end

  -- ── the helper, when a program is there ────────────────────────────────────
  local program = vim.env.LIB_FS_HELPER_TEST
  if not program or program == "" then
    program = vim.fn.fnamemodify(vim.fn.getcwd(), ":h")
      .. "/filetree.nvim/helper/target/release/"
      .. helper.binary_name()
  end
  if helper.blocked() then
    H.skipped("the helper tier", helper.blocked())
  elseif not uv.fs_stat(program) then
    H.skipped("the helper tier", "no program (" .. program .. ")")
  else
    helper.configure(program)
    -- the first request only starts the `--version` check (and goes to the next tier); the helper runs after it
    helper.request("size", ".", function() end)
    vim.wait(10000, function()
      return helper.state().running
    end, 10)
    eq(helper.state().running, true, "with a program: the helper is started by the first request")
    eq((fast.tier()), "helper", "with a program: the helper lists")
    for _, case in ipairs({
      { ignore = "none" },
      { ignore = "none", hidden = false },
      { ignore = "none", exclude = { "*.log", "node_modules" } },
      { ignore = "none", max_depth = 2 },
      { ignore = "names", names = { "sub", "build" } },
    }) do
      local by_lua = listed(vim.tbl_extend("force", case, { tier = "lua" }))
      local by_helper, helper_done = listed(vim.tbl_extend("force", case, { tier = "helper" }))
      eq(
        by_helper,
        by_lua,
        "the helper lists what the walk lists: "
          .. vim.inspect(case, { newline = " ", indent = "" })
      )
      eq(helper_done, true, "... and is done (the answers came back through lib.nvim.fs.helper)")
    end
    local _, bad = listed({ tier = "helper", exclude = { "a[" } })
    eq(bad, false, "a glob the helper cannot parse: done false")

    local bytes, tier
    fast.size(root, function(b, _, t)
      bytes, tier = b, t
    end)
    vim.wait(5000, function()
      return tier ~= nil
    end, 5)
    eq(tier, "helper", "size through the helper")
    local lua_bytes
    fast.size(root, function(b)
      lua_bytes = b
    end, { tier = "lua" })
    vim.wait(5000, function()
      return lua_bytes ~= nil
    end, 5)
    eq(bytes, lua_bytes, "... the same bytes as the walk")

    -- a helper that ends during a listing: the next tier finishes it, nothing twice
    for i = 1, 30 do
      for j = 1, 100 do
        mkfile(("many/d%02d/f%03d.txt"):format(i, j))
      end
    end
    local paths, finished = {}, nil
    fast.list(root, { ignore = "none" }, function(batch)
      vim.list_extend(paths, batch)
      helper.stop()
    end, function(success)
      finished = success
    end)
    vim.wait(15000, function()
      return finished ~= nil
    end, 5)
    local count, unique = #paths, {}
    for _, p in ipairs(paths) do
      unique[p] = true
    end
    eq(vim.tbl_count(unique), count, "a helper that ends: no path twice")
    eq(count, 3009, "... and every file is there")
    helper.configure(false)
  end

  vim.fn.delete(root, "rf")
  vim.fn.delete(outside, "rf")

  -- ── a tool killed by a signal (exit status 0) did not list everything ───────
  if vim.fn.has("win32") == 0 then
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    local fake = dir .. "/fd"
    vim.fn.writefile({ "#!/bin/sh", "echo " .. dir .. "/one", "kill -9 $$" }, fake)
    uv.fs_chmod(fake, 493) -- 0755
    local answer
    -- a fresh module: the loaded one remembers where `fd` is
    package.loaded["lib.nvim.fs.fast"] = nil
    H.with_patched(vim.env, "PATH", dir .. ":" .. vim.env.PATH, function()
      require("lib.nvim.fs.fast").list(dir, { tier = "fd" }, function() end, function(done_ok)
        answer = done_ok
      end)
      vim.wait(10000, function()
        return answer ~= nil
      end, 10)
    end)
    package.loaded["lib.nvim.fs.fast"] = fast
    eq(answer, false, "killed tool: the listing is not reported as complete")
    vim.fn.delete(dir, "rf")
  end
end
