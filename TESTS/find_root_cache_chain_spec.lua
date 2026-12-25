-- TESTS/find_root_cache_chain_spec.lua — how often lib.nvim.fs.find_root touches the disk, synchronously, on the
-- main loop.
--
-- With `cache_chain = true` the walk is done by find_root itself. This spec counts, per folder of a tree of its own,
-- the folder listings and the single queries of one `find` call, for plain markers and for a set with a glob.
--
-- The rule it holds the module to: a marker set without a glob needs no listing -- "plain names cost one stat each
-- per directory; only a set with a glob in it lists the directories" (find_upward_dir/README.md). A listing is the
-- expensive one of the two: its cost grows with the folder, and on a slow mount every level of the walk waits.

local find_root = require("lib.nvim.fs.find_root")

local uv = vim.uv or vim.loop

local WINDOWS = vim.fn.has("win32") == 1

---One spelling per path: forward slashes, no trailing one, and no case on Windows (drive letter included).
---@param path string
---@return string
local function key(path)
  path = path:gsub("\\", "/")
  path = path:gsub("(.)/+$", "%1")
  if WINDOWS then
    path = path:lower()
  end
  return path
end

---Every synchronous way to look at the disk that find_root has today or could reasonably switch to.
---`vim.fs.*` is not listed: what it reads goes through `vim.uv` and is counted there.
local WATCHED = {
  { uv, "fs_scandir", "list" },
  { uv, "fs_opendir", "list" },
  { vim.fn, "readdir", "list" },
  { vim.fn, "readdirex", "list" },
  { vim.fn, "glob", "list" },
  { vim.fn, "globpath", "list" },
  { uv, "fs_stat", "single" },
  { uv, "fs_lstat", "single" },
  { uv, "fs_access", "single" },
  { uv, "fs_realpath", "single" },
  { vim.fn, "isdirectory", "single" },
  { vim.fn, "filereadable", "single" },
  { vim.fn, "getftype", "single" },
}

---Run `fn` and report every synchronous access to a path at or below `base`. A call with a callback runs off the
---main loop and is not counted.
---@param base string `key()` of the tree's own folder
---@param delay_ms integer What each listing sleeps before it answers.
---@param fn fun(): any
---@return { kind: "list"|"single", name: string, path: string }[] seen
---@return any result
local function watch(base, delay_ms, fn)
  local seen, originals = {}, {}
  for i, entry in ipairs(WATCHED) do
    local target, name, kind = entry[1], entry[2], entry[3]
    local original = target[name]
    originals[i] = original
    target[name] = function(path, ...)
      local async = false
      for n = 1, select("#", ...) do
        async = async or type((select(n, ...))) == "function"
      end
      if not async and type(path) == "string" then
        local k = key(path)
        if k == base or vim.startswith(k, base .. "/") then
          seen[#seen + 1] = { kind = kind, name = name, path = k }
          if kind == "list" and delay_ms > 0 then
            uv.sleep(delay_ms)
          end
        end
      end
      return original(path, ...)
    end
  end
  local done, result = pcall(fn)
  for i, entry in ipairs(WATCHED) do
    entry[1][entry[2]] = originals[i]
  end
  if not done then
    error(result, 0)
  end
  return seen, result
end

---@param H table
return function(H)
  local eq, ok = H.eq, H.ok

  -- ── the tree: <tmp>/ws/proj/{.git/,demo.rockspec} and twelve levels below, then two more ──
  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, "p")
  tmp = (assert(uv.fs_realpath(tmp)):gsub("\\", "/"))

  local proj = tmp .. "/ws/proj"
  local deep = proj
  for i = 1, 12 do
    deep = deep .. "/d" .. i
  end
  local deeper = deep .. "/e1/e2"
  vim.fn.mkdir(deeper, "p")
  vim.fn.mkdir(proj .. "/.git", "p")
  for _, file in ipairs({
    proj .. "/demo.rockspec",
    deep .. "/a.lua",
    deep .. "/b.lua",
    deeper .. "/c.lua",
  }) do
    vim.fn.writefile({ "x" }, file)
  end

  local base = key(tmp)
  local proj_key, deep_key = key(proj), key(deep)

  -- the folders of the tree, to tell a query about a folder from a query about an entry in it
  local folders = {}
  do
    local current = key(deeper)
    while #current >= #base do
      folders[current] = true
      current = vim.fs.dirname(current)
    end
  end

  ---The folder an access was about.
  local function folder_of(path)
    return folders[path] and path or vim.fs.dirname(path)
  end

  ---@return { calls: integer, folders: integer, max: integer, per: table<string, integer> }
  local function tally(seen, kind)
    local out = { calls = 0, folders = 0, max = 0, per = {} }
    for _, access in ipairs(seen) do
      if access.kind == kind then
        local folder = folder_of(access.path)
        if not out.per[folder] then
          out.folders = out.folders + 1
        end
        out.per[folder] = (out.per[folder] or 0) + 1
        out.calls = out.calls + 1
        out.max = math.max(out.max, out.per[folder])
      end
    end
    return out
  end

  local PLAIN = { ".git", "package.json" }
  local GLOB = { ".git", "*.rockspec" }
  local CALLS = {
    { name = "first", file = deep .. "/a.lua" },
    { name = "same folder", file = deep .. "/b.lua" },
    { name = "deeper folder", file = deeper .. "/c.lua" },
  }
  local VARIANTS = {
    { name = "plain", markers = PLAIN, chain = false },
    { name = "plain + cache_chain", markers = PLAIN, chain = true },
    { name = "glob", markers = GLOB, chain = false },
    { name = "glob + cache_chain", markers = GLOB, chain = true },
  }

  local counts = {}
  for _, variant in ipairs(VARIANTS) do
    local finder = find_root({ markers = variant.markers, cache_chain = variant.chain })
    counts[variant.name] = {}
    for _, call in ipairs(CALLS) do
      local seen, root = watch(base, 0, function()
        return finder.find(call.file)
      end)
      local label = variant.name .. ", " .. call.name
      ok(root ~= nil, label .. ": a root is found")
      eq(key(root), proj_key, label .. ": the root is the project folder")

      local list, single = tally(seen, "list"), tally(seen, "single")
      counts[variant.name][call.name] = { list = list, single = single, seen = seen }
      print(
        ("find_root count | %-19s | %-13s | listings %2d in %2d folders (max %d) | single %2d in %2d folders (max %d)\n"):format(
          variant.name,
          call.name,
          list.calls,
          list.folders,
          list.max,
          single.calls,
          single.folders,
          single.max
        )
      )
    end
  end

  -- ── the counter sees something: without these the zeros below would prove nothing ──
  ok(counts["plain"]["first"].single.calls >= 13, "plain: every folder of the walk is queried")
  ok(
    counts["glob"]["first"].list.calls >= 13,
    "glob: every folder of the walk is listed, a glob needs that"
  )
  ok(counts["glob + cache_chain"]["first"].list.calls >= 13, "glob + cache_chain: the same")

  -- ── documented and true today ──
  for _, call in ipairs(CALLS) do
    eq(
      counts["plain"][call.name].list.calls,
      0,
      "plain without cache_chain lists nothing, " .. call.name
    )
  end

  -- a folder that was passed once is not walked again. The one query left is about the given path itself.
  for _, variant in ipairs({ "plain", "plain + cache_chain", "glob", "glob + cache_chain" }) do
    local again = counts[variant]["same folder"]
    eq(again.list.calls, 0, variant .. ", same folder: nothing is listed")
    eq(again.single.calls, 1, variant .. ", same folder: one query, the given path")
  end
  for _, variant in ipairs({ "plain + cache_chain", "glob + cache_chain" }) do
    for _, access in ipairs(counts[variant]["deeper folder"].seen) do
      ok(
        vim.startswith(folder_of(access.path), deep_key .. "/"),
        variant
          .. ", deeper folder: the walk stops at the first folder it knows, but asked about "
          .. access.path
      )
    end
  end

  -- ── a slow listing, for the record only: the time is printed, not asserted ──
  for _, variant in ipairs(VARIANTS) do
    local finder = find_root({ markers = variant.markers, cache_chain = variant.chain })
    local from = uv.hrtime()
    local seen = watch(base, 20, function()
      return finder.find(CALLS[1].file)
    end)
    print(
      ("find_root slow  | %-19s | first call, 20 ms per listing: %6.1f ms for %d listings\n"):format(
        variant.name,
        (uv.hrtime() - from) / 1e6,
        tally(seen, "list").calls
      )
    )
  end

  -- ── the point of this spec: plain markers need no listing, with cache_chain either ──
  local listed = {}
  for _, call in ipairs(CALLS) do
    listed[#listed + 1] = counts["plain + cache_chain"][call.name].list.calls
  end
  eq(
    table.concat(listed, "/"),
    "0/0/0",
    "plain markers with cache_chain list no folder (listings of first call/same folder/deeper folder)"
  )
end
