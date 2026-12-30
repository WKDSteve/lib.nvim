-- TESTS/find_upward_unc_spec.lua — the paths the upward walk asks the file system about, for a UNC folder.
--
-- `vim.fs.joinpath` makes one slash of the two such a path starts with. Every query here goes to a stand-in that
-- records the path and answers "not there": nothing is looked up, on this computer or on a network.
--
-- Both systems are played on every system: `matcher.WINDOWS` alone is not enough, the walk goes up with
-- `vim.fs.dirname` and joins with `vim.fs.joinpath`, which differ too. The stand-ins below are compared with the
-- real ones of the system the spec runs on. `vim.fs.normalize` is only reached for a marker that is found: never here.

local find_upward_dir = require("lib.nvim.fs.find_upward_dir")
local matcher = require("lib.nvim.fs.find_upward_dir.matcher")

local uv = vim.uv or vim.loop

---`vim.fs.dirname` as runtime/lua/vim/fs.lua of Neovim 0.11 and 0.12 has it, for one system or the other.
---@param windows boolean
---@param file string
---@return string
local function dirname_lua(windows, file)
  if windows then
    file = file:gsub("\\", "/")
    if file:match("^%w:/?$") then
      return file
    end
  end
  if not file:match("/") then
    return "."
  elseif file == "/" or file:match("^/[^/]+$") then
    return "/"
  end
  local dir = file:match("/$") and file:sub(1, #file - 1) or file:match("^(/?.+)/")
  if windows and dir:match("^%w:$") then
    return dir .. "/"
  end
  return dir
end

---`vim.fs.joinpath` for two parts, neither empty.
---@param windows boolean
---@param dir string
---@param name string
---@return string
local function joinpath(windows, dir, name)
  local path = dir .. "/" .. name
  return (path:gsub(windows and "[/\\][/\\]*" or "//+", "/"))
end

---What the walk can run on. Neovim 0.13 takes `dirname` from `fnamemodify(":h")`, which differs at the top: on
---Windows a share is its own parent (before, the walk could go on above it) and has a slash at the end when it is
---reached from below, elsewhere all slashes a path starts with
---stay (the parent of `//server` is `//`, before it `/`).
local ELSEWHERE = {
  {
    name = "elsewhere up to 0.12",
    windows = false,
    dirname = function(file)
      return dirname_lua(false, file)
    end,
  },
  {
    name = "elsewhere from 0.13",
    windows = false,
    dirname = function(file)
      if file:find("^//+[^/]*$") then
        return file:match("^/+")
      end
      return dirname_lua(false, file)
    end,
  },
}
local WINDOWS = {
  {
    name = "Windows up to 0.12",
    windows = true,
    dirname = function(file)
      return dirname_lua(true, file)
    end,
  },
  {
    name = "Windows from 0.13",
    windows = true,
    dirname = function(file)
      local path = file:gsub("\\", "/")
      if path:find("^//[^/?.][^/]*/[^/]+/?$") then
        return path
      end
      local dir = dirname_lua(true, path)
      return matcher.is_share_root(dir) and dir:gsub("/?$", "/", 1) or dir
    end,
  },
}

---What `fn` asked the file system for, in order, on the system it plays.
---@param H table
---@param system { windows: boolean, dirname: fun(file: string): string }
---@param fn fun()
---@return string[]
local function asked(H, system, fn)
  local seen = {}
  local function missing(path)
    seen[#seen + 1] = path
    return nil, "ENOENT: no such file or directory", "ENOENT"
  end
  local function join(dir, name)
    return joinpath(system.windows, dir, name)
  end
  local function play(run)
    H.with_patched(matcher, "WINDOWS", system.windows, function()
      H.with_patched(vim.fs, "dirname", system.dirname, function()
        H.with_patched(vim.fs, "joinpath", join, run)
      end)
    end)
  end
  play(function()
    H.with_patched(uv, "fs_stat", missing, function()
      H.with_patched(uv, "fs_lstat", missing, function()
        H.with_patched(uv, "fs_access", function(path)
          seen[#seen + 1] = path
          return false
        end, function()
          H.with_patched(uv, "fs_scandir", function(path, callback)
            seen[#seen + 1] = path
            if not callback then
              return nil, "ENOENT: no such file or directory", "ENOENT"
            end
            callback("ENOENT: no such file or directory", nil)
            return true
          end, fn)
        end)
      end)
    end)
  end)
  matcher.forget()
  return seen
end

---What a `find_root` finder asks for from `from`; the queried path counts as a folder.
---@param H table
---@param system { windows: boolean, dirname: fun(file: string): string }
---@param opts table
---@param from string
---@return string[]
local function walked(H, system, opts, from)
  local found
  local seen = asked(H, system, function()
    H.with_patched(vim.fn, "isdirectory", function()
      return 1
    end, function()
      found = require("lib.nvim.fs.find_root")(opts).find(from)
    end)
  end)
  H.eq(found, nil, "nothing is there")
  return seen
end

---The root a `find_root` finder gives when the marker is in `//server/share`; every path counts as a folder.
---@param H table
---@param system { windows: boolean, dirname: fun(file: string): string }
---@param opts table
---@param from string
---@return string|nil
local function found_at_share(H, system, opts, from)
  local found
  local function stat(path)
    return path == "//server/share/.git" and { type = "directory" } or nil
  end
  local function find()
    found = require("lib.nvim.fs.find_root")(opts).find(from)
  end
  -- { table, name, stand-in }, each put in place around the ones before it
  local patches = {
    { uv, "fs_stat", stat },
    { uv, "fs_lstat", stat },
    {
      uv,
      "fs_access",
      function(path)
        return path:find("^//server/share/?$") ~= nil
      end,
    },
    {
      vim.fn,
      "isdirectory",
      function()
        return 1
      end,
    },
    {
      -- as the real one answers for such a path on Windows; another system would make one slash of the two
      vim.fs,
      "normalize",
      function(path)
        return path
      end,
    },
  }
  local run = find
  for _, patch in ipairs(patches) do
    local inner = run
    run = function()
      H.with_patched(patch[1], patch[2], patch[3], inner)
    end
  end
  asked(H, system, run)
  return found
end

local CHAIN = { markers = { ".git" }, cache_chain = true }
local SKIPPING = { markers = { ".git" }, cache_chain = true, skip_dirs = { "node_modules" } }

---@param H table
return function(H)
  local eq = H.eq

  ---@param got string[]
  ---@param want string[]
  local function same(got, want, msg)
    eq(table.concat(got, "  "), table.concat(want, "  "), msg)
  end

  for _, system in ipairs(WINDOWS) do
    -- ── the walk without `cache_chain` ─────────────────────────────────────────
    same(
      asked(H, system, function()
        find_upward_dir({ ".git" }, "//server/share/x/y")
      end),
      { "//server/share/x/y/.git", "//server/share/x/.git", "//server/share/.git" },
      system.name .. ": both slashes, and the walk ends at the share"
    )
    same(
      asked(H, system, function()
        find_upward_dir({ ".git" }, "//server/share/")
      end),
      { "//server/share/.git" },
      system.name .. ": the share itself, written with a slash at the end"
    )
    same(
      asked(H, system, function()
        find_upward_dir({ ".git" }, "//?/UNC/server/share/x")
      end),
      { "//?/UNC/server/share/x/.git", "//?/UNC/server/share/.git" },
      system.name .. ": a share in its device spelling"
    )
    same(
      asked(H, system, function()
        find_upward_dir({ ".git" }, "//?/C:/x")
      end),
      { "//?/C:/x/.git", "//?/C:/.git" },
      system.name .. ": a drive in its device spelling"
    )
    -- with a glob each folder is listed, under the name the walk has for it
    same(
      asked(H, system, function()
        find_upward_dir({ "*.rockspec" }, "//server/share/x")
      end),
      { "//server/share/x", "//server/share" },
      system.name .. ": a glob ends at the share too"
    )

    -- ── find_root: the chain walk, and where `skip_dirs` moves its start ───────
    same(
      walked(H, system, CHAIN, "//server/share/x"),
      { "//server/share/x/.git", "//server/share/.git" },
      system.name .. ": the chain walk ends at the share"
    )
    same(
      walked(H, system, SKIPPING, "//server/share/p/node_modules/x"),
      { "//server/share/p/.git", "//server/share/.git" },
      system.name .. ": skip_dirs starts above the folder, with both slashes"
    )
    same(
      walked(H, system, SKIPPING, "//node_modules/share/x"),
      { "//node_modules/share/x/.git", "//node_modules/share/.git" },
      system.name .. ": a server is no folder to skip"
    )
    same(
      walked(H, system, SKIPPING, "//server/node_modules/x"),
      {},
      system.name .. ": nothing above a share to start at"
    )

    -- ── one spelling of the share, whether the walk comes to it or starts there ──
    for _, stop in ipairs({ "//server/share", "//server/share/" }) do
      same(
        asked(H, system, function()
          find_upward_dir({ ".git" }, "//server/share/x", { stop = stop })
        end),
        { "//server/share/x/.git" },
        system.name .. ": the walk stops below " .. stop
      )
    end
    same(
      walked(H, system, { markers = { ".git" }, max_depth = 0 }, "//server/share/x"),
      { "//server/share/x/.git" },
      system.name .. ": max_depth = 0 does not reach the share"
    )
    for _, from in ipairs({ "//server/share/x", "//server/share", "//server/share/" }) do
      for _, chain in ipairs({ true, false }) do
        eq(
          found_at_share(H, system, { markers = { ".git" }, cache_chain = chain }, from),
          "//server/share",
          ("%s: the share as a root, from %s, cache_chain = %s"):format(
            system.name,
            from,
            tostring(chain)
          )
        )
      end
    end
    same(
      asked(H, system, function()
        find_upward_dir({ "*.rockspec" }, "//?/C:/x")
      end),
      { "//?/C:/x", "//?/C:/" },
      system.name .. ": a drive in its device spelling is listed as a folder, not as the device"
    )

    -- ── the plain names beside a glob whose listing has not come ───────────────
    same(
      asked(H, system, function()
        H.with_patched(matcher, "BUDGET_MS", 0, function()
          local names = { "*.rockspec", ".git" }
          matcher.holds(matcher.build(names), "//server/share/x", matcher.walk(), names)
        end)
      end),
      { "//server/share/x/.git" },
      system.name .. ": holds, a plain name asked beside an unlisted glob"
    )
    -- ── and the walk with `cache_chain`, which asks through the same helper ────
    same(
      asked(H, system, function()
        matcher.holds(matcher.build({ ".git" }), "//server/share/x", nil, { ".git" })
      end),
      { "//server/share/x/.git" },
      system.name .. ": holds, a set of plain names"
    )
  end

  for _, system in ipairs(ELSEWHERE) do
    same(
      asked(H, system, function()
        find_upward_dir({ ".git" }, "//server/share/x")
      end),
      { "//server/share/x/.git", "//server/share/.git", "//server/.git", "/.git" },
      system.name .. ": the walk goes on to the root, as it did"
    )
    same(
      walked(H, system, CHAIN, "//server/share"),
      { "//server/share/.git", "//server/.git", "/.git" },
      system.name .. ": the chain walk goes on"
    )
    same(
      walked(H, system, SKIPPING, "/p/node_modules/x"),
      { "/p/.git", "/.git" },
      system.name .. ": an ordinary path as before"
    )
  end

  -- ── the stand-ins are what the system here does ────────────────────────────
  local at = vim.fn.has("nvim-0.13") == 1 and 2 or 1 -- the stand-in of this Neovim
  if package.config:sub(1, 1) == "\\" then
    ---@param path string
    local function bare(path)
      return (path:gsub("\\", "/"):gsub("(.)/+$", "%1"))
    end
    for _, path in ipairs({
      "//server/share/x/y",
      "//server/share/x",
      "//?/C:/x",
      "//?/UNC/server/share/x",
    }) do
      eq(
        bare(vim.fs.dirname(path)),
        bare(WINDOWS[1].dirname(path)),
        "dirname here, " .. vim.inspect(path)
      )
    end
    local share = "//server/share"
    local above = bare(vim.fs.dirname(share))
    eq(above, bare(WINDOWS[at].dirname(share)), "dirname here, of a share")
    eq(vim.fs.joinpath(share, ".git"), joinpath(true, share, ".git"), "joinpath here")
  else
    for _, start in ipairs({ "//server/share/x/y", "//server/share/", "/a/b" }) do
      local path = start
      repeat
        local parent = ELSEWHERE[at].dirname(path)
        eq(vim.fs.dirname(path), parent, "dirname here, " .. vim.inspect(path))
        eq(vim.fs.joinpath(path, ".git"), joinpath(false, path, ".git"), "joinpath here")
        local done = parent == path
        path = parent
      until done
    end
  end

  -- ── a joinpath that keeps both slashes gets no third ───────────────────────
  H.with_patched(vim.fs, "joinpath", function(...)
    return table.concat({ ... }, "/")
  end, function()
    eq(
      matcher.join("//server/share", ".git"),
      "//server/share/.git",
      "nothing is added to two slashes"
    )
  end)

  -- ── every other path is joined as before ───────────────────────────────────
  do
    H.with_patched(matcher, "WINDOWS", true, function()
      for dir, top in pairs({
        ["//server/share"] = true,
        ["\\\\server\\share\\"] = true,
        ["//wsl$/Ubuntu"] = true,
        ["//server/share/x"] = false,
        ["//server"] = false,
        ["//./C:"] = true,
        ["//?/C:/x"] = false,
        ["//?/UNC/server"] = false,
        ["//?/unc/server/share"] = true,
      }) do
        eq(matcher.is_share_root(dir), top, "share root " .. vim.inspect(dir))
      end
      for dir, top in pairs({
        ["\\\\server\\share\\"] = "//server/share",
        ["//?/UNC/server/share/"] = "//?/UNC/server/share",
        ["//?/C:"] = "//?/C:/",
        ["//?/Volume{0}/"] = "//?/Volume{0}/",
        ["//server/share/x/"] = "//server/share/x/",
        ["C:/"] = "C:/",
      }) do
        eq(matcher.top(dir), top, "top " .. vim.inspect(dir))
      end
    end)

    for _, dir in ipairs({
      "/",
      "//",
      "///x",
      "C:/",
      "C:\\",
      "C:",
      ".",
      "/a/",
      "a\\b",
      "C:\\a\\",
      "/a//b",
    }) do
      for _, windows in ipairs({ true, false }) do
        H.with_patched(matcher, "WINDOWS", windows, function()
          eq(matcher.join(dir, ".git"), vim.fs.joinpath(dir, ".git"), "join " .. vim.inspect(dir))
          eq(matcher.is_share_root(dir), false, "no share: " .. vim.inspect(dir))
        end)
      end
    end

    -- a generator of its own: `math.random` belongs to every spec of the run
    local state = 20261226
    local function pick(n)
      state = (state * 48271) % 2147483647
      return state % n + 1
    end
    local PIECES = { "/", "/", "\\", "a", "b c", ".", "..", "C:", "?", "$x", "ü", "~" }
    local compared = 0
    for _ = 1, 4000 do
      local parts = {}
      for i = 1, pick(8) do
        parts[i] = PIECES[pick(#PIECES)]
      end
      local dir = table.concat(parts)
      -- a UNC start is the one thing that may differ
      if not (dir:find("^[/\\][/\\][^/\\]") or dir:find("^//[^/]")) then
        compared = compared + 1
        eq(matcher.join(dir, "m"), vim.fs.joinpath(dir, "m"), "join " .. vim.inspect(dir))
      end
    end
    H.ok(compared > 3000, "most made-up paths are no UNC paths")
  end
end
