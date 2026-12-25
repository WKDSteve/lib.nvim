-- TESTS/fs_find_root_slow_spec.lua -- a folder that takes long to list (a large one on a network path)
-- must not hold up the root finders when a marker is a glob. The slowness is a stand-in for
-- `uv.fs_scandir`: asked with a callback, the answer is held back until `release()`; asked without
-- one, the call blocks for SLOW_MS.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv
  local find_upward_dir = require("lib.nvim.fs.find_upward_dir")
  local find_root = require("lib.nvim.fs.find_root")
  local matcher = require("lib.nvim.fs.find_upward_dir.matcher")

  local SLOW_MS = 3000
  local LIMIT_MS = 2000 -- far above the budget, below one blocking listing

  local base = require("lib.nvim.fs.normkey")(vim.fn.tempname())
  local outer, slow, sub = base .. "/outer", base .. "/outer/slow", base .. "/outer/slow/sub"
  vim.fn.mkdir(sub, "p")
  for _, path in ipairs({
    outer .. "/top.rockspec",
    slow .. "/near.rockspec",
    slow .. "/plain.toml",
  }) do
    assert(io.open(path, "w")):close()
  end

  local asked = 0 -- listings of the slow folder
  local held = {}
  local real_scandir = uv.fs_scandir

  ---@param dir string
  ---@param callback? fun(err: string?, handle: uv.uv_fs_t?)
  local function scandir(dir, callback)
    if dir ~= slow then
      return real_scandir(dir, callback)
    end
    asked = asked + 1
    if not callback then
      uv.sleep(SLOW_MS)
      return real_scandir(dir)
    end
    held[#held + 1] = callback
    return true
  end

  ---The slow folder answers every question so far.
  local function release()
    local callbacks, left = held, #held
    held = {}
    for _, callback in ipairs(callbacks) do
      real_scandir(slow, function(err, handle)
        callback(err, handle)
        left = left - 1
      end)
    end
    ok(
      vim.wait(10000, function()
        return left == 0
      end, 1),
      "slow folder: the stand-in answers"
    )
  end

  ---Nothing is known of the slow folder, and nobody has asked for it.
  local function reset()
    release()
    matcher.forget()
    asked = 0
  end

  ---@param label string
  ---@param fn fun(): string?
  ---@return string?
  local function timed(label, fn)
    local started = uv.hrtime()
    local result = fn()
    local ms = (uv.hrtime() - started) / 1e6
    ok(ms < LIMIT_MS, ("%s: the caller is not held up (%d ms)"):format(label, ms))
    return result
  end

  local function checks()
    -- ── find_upward_dir ─────────────────────────────────────────────────
    local function upward(walk)
      return find_upward_dir({ "*.rockspec" }, sub, { stop = base, walk = walk })
    end
    timed("find_upward_dir", upward)
    reset()
    local walk = matcher.walk()
    timed("find_upward_dir, with a walk", function()
      return upward(walk)
    end)
    eq(walk.incomplete, true, "find_upward_dir: the walk says that a folder is missing")
    walk = matcher.walk()
    local guess = timed("find_upward_dir, again", function()
      return upward(walk)
    end)
    eq(guess, outer, "find_upward_dir: a marker further up is found meanwhile")
    eq(walk.incomplete, true, "find_upward_dir: ... as a guess")
    eq(asked, 1, "find_upward_dir: a folder that is being listed is not asked again")
    release()
    walk = matcher.walk()
    eq(upward(walk), slow, "find_upward_dir: the late answer is used")
    eq(walk.incomplete, nil, "find_upward_dir: ... and is no guess")
    eq(upward(), slow, "find_upward_dir: the next call has it too")
    eq(asked, 1, "find_upward_dir: ... without another listing")

    -- ── find_root ───────────────────────────────────────────────────────
    for label, chain in pairs({ plain = false, chain = true }) do
      reset()
      local name = "find_root, " .. label
      local finder = find_root({ markers = { "*.rockspec" }, max_depth = 2, cache_chain = chain })
      timed(name, function()
        return finder.find(sub)
      end)
      eq(finder.find(sub), outer, name .. ": a guess while the folder is being listed")
      release()
      eq(finder.find(sub), slow, name .. ": the guess was not cached")
      matcher.forget()
      eq(finder.find(sub), slow, name .. ": the answer is cached")
      eq(asked, 1, name .. ": one listing in all")
      finder.clear()
      timed(name .. ", cleared", function()
        return finder.find(sub)
      end)
      eq(asked, 2, name .. ": clear() drops the kept listing as well")
    end

    -- ── clear() while the folder is being listed ────────────────────────
    reset()
    local cleared = find_root({ markers = { "*.rockspec" }, max_depth = 2 })
    cleared.find(sub)
    cleared.clear()
    eq(cleared.find(sub), outer, "cleared under way: still a guess")
    eq(asked, 1, "cleared under way: no second listing beside the first")
    release()
    walk = matcher.walk()
    cleared.find(sub, walk)
    eq(asked, 2, "cleared under way: the old answer does not count, the folder is listed again")
    eq(walk.incomplete, true, "find_root: the walk says that the root is a guess")
    release()
    eq(cleared.find(sub), slow, "cleared under way: the new answer does")
    eq(cleared.find(sub:gsub("%%", "%%")), slow, "find_root: a second value that is no walk")

    -- ── root_policy: the real root is pinned, not the guess ─────────────
    reset()
    local nearest = find_root({ markers = { "*.rockspec" }, max_depth = 2, cache_chain = true })
    local policy = require("lib.nvim.fs.root_policy").new({
      mode = "nearest",
      chdir = false,
      find_root = function(file, _, given)
        return nearest.find(file, given)
      end,
    })
    timed("root_policy", function()
      policy.decide(sub)
    end)
    policy.decide(sub)
    eq(policy.pinned(), nil, "root_policy: a guess is not pinned")
    release()
    eq((policy.decide(sub) or {}).root, slow, "root_policy: the late answer arrives")
    eq(policy.pinned(), slow, "root_policy: ... and is pinned")

    -- ── plain names need no listing ─────────────────────────────────────
    reset()
    local mixed = find_root({ markers = { "*.nothing", "plain.toml" }, max_depth = 2 })
    local root = timed("a plain name beside a glob", function()
      return mixed.find(sub)
    end)
    eq(root, slow, "a plain name beside a glob is found in a slow folder")

    reset()
    local names = find_root({ markers = { "plain.toml" }, max_depth = 2, cache_chain = true })
    eq(names.find(sub), slow, "find_root, chain: plain names")
    eq(asked, 0, "find_root, chain: plain names list no folder")

    -- ── polymorphic_rootresolver ────────────────────────────────────────
    reset()
    local resolve = require("lib.nvim.fs.polymorphic_rootresolver")({
      include_stdpath_config = false,
      markers = { "*.nothing", "plain.toml" },
    })
    walk = matcher.walk()
    root = timed("polymorphic_rootresolver", function()
      return resolve(sub .. "/x.lua", nil, walk)
    end)
    eq(walk.incomplete, true, "polymorphic_rootresolver: hands the walk on")
    eq(root, slow, "polymorphic_rootresolver: the next marker decides")

    -- ── in a fast event, where vim.wait() is not allowed ────────────────
    local fast
    local timer = assert(uv.new_timer())
    timer:start(0, 0, function()
      timer:close()
      fast = { pcall(find_upward_dir, { "*.rockspec" }, outer, { stop = base }) }
    end)
    vim.wait(10000, function()
      return fast ~= nil
    end, 1)
    eq(fast and fast[2], outer, "find_upward_dir: a glob in a fast event")

    reset()
  end

  H.with_patched(matcher, "BUDGET_MS", 500, function()
    H.with_patched(uv, "fs_scandir", scandir, checks)
  end)

  -- ── folders that never answer: libuv's worker threads are not used up ──
  local dirs, waiting = {}, {}
  H.with_patched(matcher, "BUDGET_MS", 20, function()
    H.with_patched(uv, "fs_scandir", function(dir, callback)
      dirs[#dirs + 1] = dir
      waiting[#waiting + 1] = callback
      return true
    end, function()
      local matches = matcher.build({ "*.rockspec" })
      for _, dir in ipairs({ "relative-one", base .. "/two", base .. "/three" }) do
        local walk = matcher.walk()
        matcher.holds(matches, dir, walk)
        eq(walk.incomplete, true, "no answer: " .. dir)
      end
    end)
  end)
  for _, callback in ipairs(waiting) do
    callback("ENOENT", nil)
  end
  matcher.forget()
  eq(#dirs, 2, "no answer: two listings at a time")
  eq(
    dirs[1],
    vim.fs.joinpath(uv.cwd(), "relative-one"),
    "a relative folder is listed by its absolute path"
  )
  vim.fn.delete(base, "rf")
end
