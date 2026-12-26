-- TESTS/find_root_marker_kinds_spec.lua — what counts as a marker for lib.nvim.fs.find_root.
--
-- With `cache_chain = true` a folder used to be listed, and a marker was there when an entry of that exact name was.
-- Without a glob the folder is now asked for each marker by name, which is not the same question: a dangling link,
-- a name with a folder in it, a folder that cannot be read and a file system that ignores case answer differently.
-- Every case here was recorded against the listing walk and has to stay, but for upper and lower case: there the
-- file system has the say, as in the walk without `cache_chain`.

local find_root = require("lib.nvim.fs.find_root")
local matcher = require("lib.nvim.fs.find_upward_dir.matcher")

local uv = vim.uv or vim.loop

local WINDOWS = vim.fn.has("win32") == 1

---A marker no tree holds. A set with a glob in it is listed, so a finder given this one too is the listing walk.
local NEVER = "zz-no-such-marker-?-zz"

---@param markers string[]
---@return string[]
local function listed(markers)
  local out = vim.list_extend({}, markers)
  out[#out + 1] = NEVER
  return out
end

---@param path string
local function mkdir(path)
  assert(vim.fn.mkdir(path, "p") == 1 or uv.fs_stat(path), path)
end

---@param path string
local function touch(path)
  local fd = assert(uv.fs_open(path, "w", 420))
  uv.fs_close(fd)
end

---@param target string
---@param path string
---@param dir boolean
---@return boolean made False where the host does not let a link be made.
local function link(target, path, dir)
  return (uv.fs_symlink(target, path, WINDOWS and { dir = dir, junction = dir } or nil)) == true
end

---@param H table
return function(H)
  local eq = H.eq

  local tmp = vim.fn.tempname()
  mkdir(tmp)
  tmp = (assert(uv.fs_realpath(tmp)):gsub("\\", "/"))

  local count = 0
  ---A fresh `<tmp>/<n>/root/sub/`, and a folder `<tmp>/<n>/away/` for what a link points at.
  ---@return string root
  ---@return string away
  local function fresh()
    count = count + 1
    local case = tmp .. "/" .. count
    mkdir(case .. "/root/sub")
    mkdir(case .. "/away")
    return case .. "/root", case .. "/away"
  end

  ---Whether `root` is found from `from`, with and without `cache_chain`. `max_depth` keeps the walk in the tree.
  ---@param label string
  ---@param root string
  ---@param markers string[]
  ---@param chain boolean Expected with `cache_chain = true`.
  ---@param plain boolean Expected without.
  ---@param from string|nil
  local function expect(label, root, markers, chain, plain, from)
    from = from or (root .. "/sub")
    local depth = from == root and 0 or 1
    for _, case in ipairs({
      { name = "cache_chain", chain = true, markers = markers, found = chain },
      { name = "cache_chain, listed", chain = true, markers = listed(markers), found = chain },
      { name = "plain", chain = false, markers = markers, found = plain },
    }) do
      local finder =
        find_root({ markers = case.markers, cache_chain = case.chain, max_depth = depth })
      local got = finder.find(from)
      eq(
        got and vim.fs.normalize(got, { expand_env = false }),
        case.found and vim.fs.normalize(root, { expand_env = false }) or nil,
        label .. " [" .. case.name .. "]"
      )
    end
  end

  -- ── what the marker is ─────────────────────────────────────────────────────
  do
    local root = fresh()
    touch(root .. "/.mark")
    expect("a file", root, { ".mark" }, true, true)
    expect("the second of two markers", root, { ".other", ".mark" }, true, true)
    expect("no such marker", root, { ".other" }, false, false)
  end
  do
    local root = fresh()
    mkdir(root .. "/.mark")
    expect("a folder", root, { ".mark" }, true, true)
  end
  do
    local root, away = fresh()
    touch(away .. "/file")
    if link(away .. "/file", root .. "/.mark", false) then
      expect("a link to a file", root, { ".mark" }, true, true)
    else
      H.skipped("a link to a file", "no symlink can be made here")
    end
  end
  do
    local root, away = fresh()
    if link(away, root .. "/.mark", true) then
      expect("a link to a folder", root, { ".mark" }, true, true)
    else
      H.skipped("a link to a folder", "no link can be made here")
    end
  end
  do
    -- the entry is there, what it points at is not: the listing sees it, `fs_stat` does not
    local root, away = fresh()
    if link(away .. "/gone", root .. "/.mark", false) then
      expect("a dangling link", root, { ".mark" }, true, false)
    else
      H.skipped("a dangling link", "no symlink can be made here")
    end
  end

  -- ── how the marker is spelled ──────────────────────────────────────────────
  for _, name in ipairs({
    "a[1]",
    "x]y[",
    "$HOME",
    "${x}",
    "two words",
    " lead",
    "~tilde",
    "p%d",
    "ümlaut",
  }) do
    local root = fresh()
    touch(root .. "/" .. name)
    expect("the name " .. vim.inspect(name), root, { name }, true, true)
  end
  if not WINDOWS then
    -- `*` and `?` make a glob, even of a name that holds them literally
    for _, name in ipairs({ "star*name", "what?name" }) do
      local root = fresh()
      touch(root .. "/" .. name)
      expect("the name " .. name, root, { name }, true, true)
      local other = fresh()
      touch(other .. "/" .. (name:gsub("[%*%?]", "X")))
      expect("the glob " .. name, other, { name }, true, true)
    end
  end
  do
    local root = fresh()
    mkdir(root .. "/a")
    touch(root .. "/a/b")
    -- a listing names one entry, never a path: only the walk without `cache_chain` finds this one
    expect("a name with a folder in it", root, { "a/b" }, false, true)
    expect("a name with a trailing separator", root, { "a/" }, false, true)
  end
  do
    local root = fresh()
    for _, name in ipairs({ ".", "..", "" }) do
      -- no listing returns these. Asked by name they are there in every folder, the queried one first.
      local chain = find_root({ markers = { name }, cache_chain = true, max_depth = 1 })
      eq(
        chain.find(root .. "/sub"),
        nil,
        "the name " .. vim.inspect(name) .. " marks nothing [cache_chain]"
      )
      local plain = find_root({ markers = { name }, max_depth = 1 })
      eq(
        vim.fs.normalize(plain.find(root .. "/sub"), { expand_env = false }),
        vim.fs.normalize(root .. "/sub", { expand_env = false }),
        "the name " .. vim.inspect(name) .. " marks the queried folder [plain]"
      )
    end
  end

  -- ── a folder that cannot be read ───────────────────────────────────────────
  do
    local root = fresh()
    mkdir(root .. "/.mark")
    assert(uv.fs_chmod(root .. "/.mark", 0))
    expect("the marker is a folder without read permission", root, { ".mark" }, true, true)
    uv.fs_chmod(root .. "/.mark", 493)
  end
  do
    local root = fresh()
    touch(root .. "/.mark")
    assert(uv.fs_chmod(root, 73)) -- 0111: entries can be asked for, the folder cannot be listed
    local listable = uv.fs_scandir(root) ~= nil
    if listable then
      H.skipped(
        "folders without permissions",
        "this host lists them all the same (Windows, or running as root)"
      )
      uv.fs_chmod(root, 493)
    else
      expect("in a folder that cannot be listed", root, { ".mark" }, false, true)
      uv.fs_chmod(root, 292) -- 0444: can be listed, an entry cannot be asked for
      expect("in a folder that cannot be entered", root, { ".mark" }, true, false, root)
      uv.fs_chmod(root, 493)
    end
  end

  -- ── upper and lower case ───────────────────────────────────────────────────
  do
    local root = fresh()
    mkdir(root .. "/.GIT")
    local ignores_case = uv.fs_stat(root .. "/.git") ~= nil
    for _, chain in ipairs({ true, false }) do
      local finder = find_root({ markers = { ".git" }, cache_chain = chain, max_depth = 1 })
      eq(
        finder.find(root .. "/sub") ~= nil,
        ignores_case,
        ".GIT is .git where the file system says so"
      )
    end
  end
  do
    -- a file system that ignores case (Windows, macOS), played by stand-ins for the two queries by name
    local root = fresh()
    mkdir(root .. "/.GIT")
    local function ignoring_case(original)
      return function(path, ...)
        local found = { original(path, ...) }
        if found[1] ~= nil then
          return unpack(found, 1, 3)
        end
        local parent, name = path:match("^(.*)/([^/]*)$")
        local handle = parent and uv.fs_scandir(parent)
        while handle do
          local entry = uv.fs_scandir_next(handle)
          if not entry then
            break
          end
          if entry:lower() == name:lower() then
            return original(parent .. "/" .. entry, ...)
          end
        end
        return unpack(found, 1, 3)
      end
    end
    H.with_patched(uv, "fs_stat", ignoring_case(uv.fs_stat), function()
      H.with_patched(uv, "fs_lstat", ignoring_case(uv.fs_lstat), function()
        -- the listing walk compared the names and found nothing for `.git`; asked by name, the file system answers
        for _, chain in ipairs({ true, false }) do
          for _, name in ipairs({ ".git", ".GIT" }) do
            local finder = find_root({ markers = { name }, cache_chain = chain, max_depth = 1 })
            eq(
              finder.find(root .. "/sub") ~= nil,
              true,
              "case ignored: " .. name .. (chain and ", cache_chain" or "")
            )
          end
        end
      end)
    end)
  end

  -- ── the folder is asked under its own name ─────────────────────────────────
  do
    -- a UNC folder keeps both of its leading slashes (stand-in: nothing is looked up on a network)
    local asked
    H.with_patched(uv, "fs_lstat", function(path)
      asked = path
      return nil, "ENOENT: no such file or directory", "ENOENT"
    end, function()
      matcher.holds(matcher.build({ ".mark" }), "//server/share", nil, { ".mark" })
    end)
    eq(asked, "//server/share/.mark", "a UNC folder")
  end

  -- ── slow is reported as before ─────────────────────────────────────────────
  do
    -- a folder where the query gets no answer is listed; while that listing is slow, the result is a guess
    local root = fresh()
    touch(root .. "/.mark")
    local budget, late = matcher.BUDGET_MS, 0
    local scandir = uv.fs_scandir
    matcher.BUDGET_MS = 20
    local done, err = pcall(function()
      local finder = find_root({ markers = { ".mark" }, cache_chain = true, max_depth = 0 })
      H.with_patched(uv, "fs_scandir", function(path, callback)
        if not callback then
          return scandir(path)
        end
        late = late + 1
        return scandir(path, function(...)
          local args, n = { ... }, select("#", ...)
          local timer = assert(uv.new_timer())
          timer:start(200, 0, function()
            timer:close()
            late = late - 1
            callback(unpack(args, 1, n))
          end)
        end)
      end, function()
        local walk = matcher.walk()
        eq(
          finder.find(root, walk) ~= nil,
          true,
          "a query that answers needs no listing, slow or not"
        )
        eq(walk.incomplete, nil, "and is no guess")
        finder.clear()
        H.with_patched(uv, "fs_lstat", function()
          return nil, "EACCES: permission denied", "EACCES"
        end, function()
          walk = matcher.walk()
          eq(finder.find(root, walk), nil, "no answer and a slow listing: nothing yet")
          eq(walk.incomplete, true, "and it is reported as a guess")
          vim.wait(5000, function()
            return late == 0
          end, 5)
          eq(finder.find(root) ~= nil, true, "the guess was not cached, the listing tells")
        end)
      end)
    end)
    vim.wait(5000, function()
      return late == 0
    end, 5)
    matcher.BUDGET_MS = budget
    matcher.forget()
    if not done then
      error(err, 0)
    end
  end

  -- ── the walk that asks by name against the walk that lists, over made-up trees ──
  do
    -- a generator of its own: `math.random` belongs to every spec of the run
    local state = 20261225
    local function pick(n)
      state = (state * 48271) % 2147483647
      return state % n + 1
    end

    -- Where the file system ignores upper and lower case, `.GIT` is met by `.git` when asked for by name and not by
    -- the listing walk: the one difference that is wanted, held by "upper and lower case" above. There the made-up
    -- trees get `.git` in its place, which keeps them otherwise the same on every system.
    mkdir(tmp .. "/.CASE")
    local other_case = uv.fs_stat(tmp .. "/.case") and ".git" or ".GIT"
    local ENTRIES =
      { ".git", ".hg", "package.json", "Cargo.toml", "a[1]", "$x", "two words", other_case }
    local MARKERS =
      { ".git", ".hg", "package.json", "Cargo.toml", "a[1]", "$x", "two words", "a/b", "nothing" }

    local queries = 0
    for tree = 1, 60 do
      local top = tmp .. "/random" .. tree
      local folders = { top }
      mkdir(top)
      for _ = 1, 4 + pick(8) do
        local path = folders[pick(#folders)] .. "/d" .. pick(3)
        if not uv.fs_stat(path) then
          mkdir(path)
          folders[#folders + 1] = path
        end
      end
      for _ = 1, pick(7) - 1 do
        local path = folders[pick(#folders)] .. "/" .. ENTRIES[pick(#ENTRIES)]
        if not uv.fs_lstat(path) then
          local kind = pick(4)
          if kind == 1 then
            mkdir(path)
          elseif kind ~= 2 or not link(tmp .. "/nowhere", path, false) then
            touch(path)
          end
        end
      end

      local markers = {}
      for _ = 1, pick(4) do
        markers[#markers + 1] = MARKERS[pick(#MARKERS)]
      end
      -- bounded, so that a miss does not walk on into the folders of the host
      local depth = pick(6) - 1
      local asked = find_root({ markers = markers, cache_chain = true, max_depth = depth })
      local listing =
        find_root({ markers = listed(markers), cache_chain = true, max_depth = depth })
      for _ = 1, 12 do
        local from = folders[pick(#folders)]
        queries = queries + 1
        eq(
          asked.find(from),
          listing.find(from),
          ("tree %d, markers %s, max_depth %d, from %s"):format(
            tree,
            vim.inspect(markers),
            depth,
            from:sub(#tmp + 1)
          )
        )
      end
    end
    eq(queries, 720, "every made-up tree was queried")
  end
end
