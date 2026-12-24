-- Test code: when something here comes back nil -- a `pcall(require, ...)`,
-- a fixture read, a uv handle -- this file must crash and name it. The nil
-- guards LuaLS asks for below would hide the very failure it exists to report.
---@diagnostic disable: need-check-nil
-- TESTS/cwd_spec.lua — lib.nvim.fs.chdir, lib.nvim.fs.dir_guard, and the
-- skip_dirs / max_depth bounds added to lib.nvim.fs.find_root.

local chdir = require("lib.nvim.fs.chdir")
local dir_guard = require("lib.nvim.fs.dir_guard")
local find_root = require("lib.nvim.fs.find_root")
local normkey = require("lib.nvim.fs.normkey")

---Build a throwaway directory tree; returns its (normalized) root.
---@param spec string[] Relative paths; a trailing "/" means directory, else file.
---@return string
local function make_tree(spec)
  local root = vim.fn.tempname()
  vim.fn.mkdir(root, "p")
  for _, rel in ipairs(spec) do
    local full = root .. "/" .. rel
    if rel:sub(-1) == "/" then
      vim.fn.mkdir(full, "p")
    else
      vim.fn.mkdir(vim.fn.fnamemodify(full, ":h"), "p")
      local f = io.open(full, "w")
      if f then
        f:write("x")
        f:close()
      end
    end
  end
  return normkey(root)
end

return function(H)
  local original_cwd = vim.fn.getcwd()

  -- ── fs.chdir ───────────────────────────────────────────────────────────────
  do
    local root = make_tree({ "a/b/" })

    local ok, err = chdir(root .. "/a/b")
    H.ok(ok, "chdir into an existing directory: " .. tostring(err))
    H.eq(normkey(vim.fn.getcwd()), root .. "/a/b", "cwd after global chdir")

    -- A trailing slash must not survive into the cwd: `getcwd()` never has one,
    -- and callers compare the two directly.
    H.ok(chdir(root .. "/a/"), "chdir with a trailing slash")
    H.eq(normkey(vim.fn.getcwd()), root .. "/a", "trailing slash stripped")

    -- `$NAME` in a directory name is no variable, although `:cd` expands it even when escaped.
    vim.env.LIB_CHDIR_SPEC = "val"
    for _, dir in ipairs({ "$LIB_CHDIR_SPEC", "val", "$VIMRUNTIME", "a ${LIB_CHDIR_SPEC} $HOME" }) do
      vim.fn.mkdir(root .. "/" .. dir, "p")
    end
    local changed = {}
    local watch = vim.api.nvim_create_autocmd("DirChanged", {
      callback = function(args)
        changed[#changed + 1] = args.match .. " " .. args.file
      end,
    })
    for scope, match in pairs({ global = "global", tab = "tabpage", win = "window" }) do
      vim.cmd("tabnew")
      H.ok(chdir(root, { scope = scope }), scope .. ": start in the tree root")
      for _, name in ipairs({ "$LIB_CHDIR_SPEC", "$VIMRUNTIME", "a ${LIB_CHDIR_SPEC} $HOME" }) do
        changed = {}
        local l_ok, l_err = chdir(root .. "/" .. name, { scope = scope })
        H.ok(l_ok, scope .. ": chdir into " .. name .. ": " .. tostring(l_err))
        H.eq(normkey(vim.fn.getcwd()), root .. "/" .. name, scope .. ": the directory itself")
        H.eq(#changed, 1, scope .. ": one DirChanged")
        H.eq(changed[1]:match("^%a+"), match, scope .. ": for that scope")
        H.eq(vim.env.LIB_CHDIR_SPEC, "val", scope .. ": the variable is back")
      end
      H.eq(vim.fn.haslocaldir(), scope == "win" and 1 or 0, scope .. ": window-local or not")
      H.eq(vim.fn.haslocaldir(-1), scope == "tab" and 1 or 0, scope .. ": tab-local or not")
      H.eq(
        chdir(root .. "/missing $LIB_CHDIR_SPEC", { scope = scope }),
        false,
        scope .. ": missing"
      )
      H.eq(vim.env.LIB_NVIM_CHDIR_TARGET, nil, scope .. ": no variable is left behind")
      vim.cmd("tabclose")
    end
    vim.api.nvim_del_autocmd(watch)
    -- the command itself fails: the variable goes away all the same
    H.with_patched(vim.api, "nvim_cmd", function()
      error("no")
    end, function()
      H.eq(chdir(root), false, "a failing command is reported")
    end)
    H.eq(vim.env.LIB_NVIM_CHDIR_TARGET, nil, "and no variable is left behind")
    vim.env.LIB_CHDIR_SPEC = nil

    -- Rejected before the command runs, never thrown.
    local bad_ok, bad_err = chdir(root .. "/does/not/exist")
    H.eq(bad_ok, false, "chdir into a missing directory fails")
    H.ok(bad_err and bad_err:match("not a directory"), "missing directory is reported")

    local file_ok = chdir(root)
    H.ok(file_ok, "chdir back to the tree root")

    -- The invalid scope is the point of the case.
    ---@diagnostic disable-next-line: assign-type-mismatch
    local scope_ok, scope_err = chdir(root, { scope = "nope" })
    H.eq(scope_ok, false, "unknown scope is rejected")
    H.ok(scope_err and scope_err:match("unknown scope"), "unknown scope is reported")

    -- Window-local scope leaves the global cwd untouched.
    local global_before = vim.fn.getcwd(-1, -1)
    H.ok(chdir(root .. "/a", { scope = "win" }), "window-local chdir")
    H.eq(normkey(vim.fn.getcwd(0, 0)), root .. "/a", "window cwd changed")
    H.eq(vim.fn.getcwd(-1, -1), global_before, "global cwd untouched by :lcd")
    vim.cmd("noautocmd cd " .. vim.fn.fnameescape(original_cwd))
  end

  -- ── fs.dir_guard ───────────────────────────────────────────────────────────
  do
    local root = make_tree({ "held/", "elsewhere/" })

    local held, err = dir_guard.hold(root .. "/held")
    H.ok(held, "guard established: " .. tostring(err))
    H.eq(held.path(), root .. "/held", "guard reports the held path")

    -- A foreign change is undone.
    vim.cmd("cd " .. vim.fn.fnameescape(root .. "/elsewhere"))
    H.eq(normkey(vim.fn.getcwd()), root .. "/held", "foreign chdir was reverted")

    -- bypass() lets the caller move, then restores.
    local bypass_saw
    held.bypass(function()
      vim.cmd("cd " .. vim.fn.fnameescape(root .. "/elsewhere"))
      bypass_saw = normkey(vim.fn.getcwd())
    end)
    H.eq(bypass_saw, root .. "/elsewhere", "bypass allows the change")
    H.eq(normkey(vim.fn.getcwd()), root .. "/held", "bypass restores the pin")

    -- update() moves the pin and keeps guarding.
    H.ok(held.update(root .. "/elsewhere"), "update moves the pin")
    H.eq(held.path(), root .. "/elsewhere", "pin moved")
    vim.cmd("cd " .. vim.fn.fnameescape(root .. "/held"))
    H.eq(normkey(vim.fn.getcwd()), root .. "/elsewhere", "new pin is enforced")

    held.release()
    H.eq(held.is_held(), false, "released guard reports it")
    vim.cmd("cd " .. vim.fn.fnameescape(root .. "/held"))
    H.eq(normkey(vim.fn.getcwd()), root .. "/held", "released guard stops enforcing")

    -- on_violation returning false accepts the change and drops the guard.
    local seen_new, seen_held
    local soft = dir_guard.hold(root .. "/held", {
      on_violation = function(new_cwd, held_dir)
        seen_new, seen_held = new_cwd, held_dir
        return false
      end,
    })
    H.ok(soft, "second guard established")
    vim.cmd("cd " .. vim.fn.fnameescape(root .. "/elsewhere"))
    H.eq(normkey(vim.fn.getcwd()), root .. "/elsewhere", "accepted change stands")
    H.eq(seen_new, root .. "/elsewhere", "on_violation got the new cwd")
    H.eq(seen_held, root .. "/held", "on_violation got the held dir")
    H.eq(soft.is_held(), false, "guard released itself")

    H.eq(dir_guard.hold(root .. "/nope"), nil, "hold on a missing directory fails")

    vim.cmd("noautocmd cd " .. vim.fn.fnameescape(original_cwd))
  end

  -- ── find_root: skip_dirs ───────────────────────────────────────────────────
  do
    local root = make_tree({
      ".git/",
      "package.json",
      "node_modules/pkg/package.json",
      "node_modules/pkg/lib/x.js",
      "node_modules/a/node_modules/b/package.json",
      "node_modules/a/node_modules/b/lib/y.js",
    })

    local plain = find_root({ markers = { ".git", "package.json" } })
    H.eq(
      normkey(plain.find(root .. "/node_modules/pkg/lib/x.js")),
      root .. "/node_modules/pkg",
      "without skip_dirs the vendored package wins"
    )

    local skipping = find_root({
      markers = { ".git", "package.json" },
      skip_dirs = { "node_modules" },
    })
    H.eq(
      normkey(skipping.find(root .. "/node_modules/pkg/lib/x.js")),
      root,
      "skip_dirs resolves past the vendor directory"
    )
    H.eq(
      normkey(skipping.find(root .. "/node_modules/a/node_modules/b/lib/y.js")),
      root,
      "nested vendor trees resolve to the outer project"
    )
    H.eq(
      normkey(skipping.find(root .. "/node_modules")),
      root,
      "the skipped directory itself resolves to its parent's root"
    )
    -- Second lookup comes from the cache — same answer, keyed by the queried dir.
    H.eq(
      normkey(skipping.find(root .. "/node_modules/pkg/lib/x.js")),
      root,
      "cached skip_dirs lookup agrees"
    )

    local chained = find_root({
      markers = { ".git", "package.json" },
      skip_dirs = { "node_modules" },
      cache_chain = true,
    })
    H.eq(
      normkey(chained.find(root .. "/node_modules/pkg/lib/x.js")),
      root,
      "skip_dirs also applies on the chain-caching path"
    )
    H.eq(
      normkey(chained.find(root .. "/node_modules/pkg/lib/x.js")),
      root,
      "chain-cached skip_dirs lookup agrees"
    )
  end

  -- ── find_root: max_depth ───────────────────────────────────────────────────
  do
    local root = make_tree({ ".git/", "a/b/c/x.lua" })

    local unbounded = find_root({ markers = { ".git" } })
    H.eq(normkey(unbounded.find(root .. "/a/b/c/x.lua")), root, "unbounded walk finds the root")

    -- The marker sits 3 levels above the queried directory.
    local too_shallow = find_root({ markers = { ".git" }, max_depth = 2 })
    H.eq(too_shallow.find(root .. "/a/b/c/x.lua"), nil, "max_depth stops short of the root")

    local deep_enough = find_root({ markers = { ".git" }, max_depth = 3 })
    H.eq(normkey(deep_enough.find(root .. "/a/b/c/x.lua")), root, "max_depth reaches the root")

    local here_only = find_root({ markers = { ".git" }, max_depth = 0 })
    H.eq(here_only.find(root .. "/a/b/c/x.lua"), nil, "max_depth 0 searches only the queried dir")
    H.eq(normkey(here_only.find(root .. "/x.lua")), root, "max_depth 0 still matches in place")

    local chained = find_root({ markers = { ".git" }, max_depth = 2, cache_chain = true })
    H.eq(chained.find(root .. "/a/b/c/x.lua"), nil, "max_depth also bounds the chain walk")
    -- What one walk leaves in the cache is no wrong answer to the next, in either order.
    H.eq(
      normkey(chained.find(root .. "/a/b")),
      root,
      "... a folder closer to the root still finds it"
    )
    H.eq(normkey(chained.find(root .. "/a")), root, "... and so does the next one")
    H.eq(chained.find(root .. "/a/b/c"), nil, "... the far one stays without")
    chained.clear()
    H.eq(normkey(chained.find(root .. "/a/b")), root, "max_depth, chain: the closer folder first")
    H.eq(chained.find(root .. "/a/b/c/x.lua"), nil, "... its cached root is too far for the other")
  end

  vim.cmd("noautocmd cd " .. vim.fn.fnameescape(original_cwd))

  -- A window or tab hold is about the window or tabpage it was made in, wherever the user goes from there.
  do
    local guard = require("lib.nvim.fs.dir_guard")
    local here = vim.fn.getcwd(-1, -1)
    local base = vim.fn.tempname()
    for _, name in ipairs({ "held", "other", "third" }) do
      vim.fn.mkdir(base .. "/" .. name, "p")
    end
    ---@param win? integer
    ---@return string
    local function leaf(win)
      return vim.fs.basename((vim.fn.getcwd(win or 0):gsub("\\", "/")))
    end

    vim.cmd("tabnew")
    local win = vim.api.nvim_get_current_win()
    local held = assert(guard.hold(base .. "/held", { scope = "win" }))
    vim.cmd("new")
    local second = vim.api.nvim_get_current_win()
    vim.cmd.lcd(vim.fn.fnameescape(base .. "/other"))
    H.eq(leaf(), "other", "dir_guard win: another window keeps its own directory")
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_set_current_win(second)
    H.eq(leaf(), "other", "dir_guard win: ... also when it is entered again")
    -- (a third one: Neovim reports no change to the directory the process is in already)
    vim.api.nvim_win_call(win, function()
      vim.cmd.lcd(vim.fn.fnameescape(base .. "/third"))
    end)
    H.eq(leaf(win), "held", "dir_guard win: the held window is put back from another one")
    vim.api.nvim_win_close(win, true)
    vim.cmd.lcd(vim.fn.fnameescape(base .. "/held"))
    H.eq(held.is_held(), false, "dir_guard win: the hold ends with its window")
    vim.cmd("tabclose")

    vim.cmd("tabnew")
    held = assert(guard.hold(base .. "/held", { scope = "tab" }))
    vim.cmd("tabnew")
    vim.cmd.tcd(vim.fn.fnameescape(base .. "/other"))
    H.eq(leaf(), "other", "dir_guard tab: another tabpage keeps its own directory")
    vim.cmd("tabprevious")
    vim.cmd.tcd(vim.fn.fnameescape(base .. "/other"))
    H.eq(leaf(), "held", "dir_guard tab: the held one is put back")
    held.release()
    vim.cmd("tabnext")
    vim.cmd("tabclose")
    vim.cmd("tabclose")
    vim.cmd.cd(vim.fn.fnameescape(here))
    vim.fn.delete(base, "rf")
  end
end
