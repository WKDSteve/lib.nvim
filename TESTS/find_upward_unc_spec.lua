-- TESTS/find_upward_unc_spec.lua — the paths the upward walk asks the file system about, for a UNC folder.
--
-- `vim.fs.joinpath` makes one slash of the two such a path starts with. Every query here goes to a stand-in that
-- records the path and answers "not there": nothing is looked up, on this computer or on a network.

local find_upward_dir = require("lib.nvim.fs.find_upward_dir")
local matcher = require("lib.nvim.fs.find_upward_dir.matcher")

local uv = vim.uv or vim.loop

---What `fn` asked the file system for, in order.
---@param H table
---@param windows boolean Which system `matcher` plays.
---@param fn fun()
---@return string[]
local function asked(H, windows, fn)
  local seen = {}
  local function missing(path)
    seen[#seen + 1] = path
    return nil, "ENOENT: no such file or directory", "ENOENT"
  end
  H.with_patched(matcher, "WINDOWS", windows, function()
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

---@param H table
return function(H)
  local eq = H.eq

  ---@param got string[]
  ---@param want string[]
  local function same(got, want, msg)
    eq(table.concat(got, "  "), table.concat(want, "  "), msg)
  end

  -- ── the walk without `cache_chain` ─────────────────────────────────────────
  same(
    asked(H, true, function()
      find_upward_dir({ ".git" }, "//server/share/x/y")
    end),
    { "//server/share/x/y/.git", "//server/share/x/.git", "//server/share/.git" },
    "Windows: both slashes, and the walk ends at the share"
  )
  same(
    asked(H, true, function()
      find_upward_dir({ ".git" }, "//server/share/")
    end),
    { "//server/share/.git" },
    "Windows: the share itself, written with a slash at the end"
  )
  same(
    asked(H, true, function()
      find_upward_dir({ ".git" }, "//?/UNC/server/share/x")
    end),
    { "//?/UNC/server/share/x/.git", "//?/UNC/server/share/.git" },
    "Windows: a share in its device spelling"
  )
  same(
    asked(H, true, function()
      find_upward_dir({ ".git" }, "//?/C:/x")
    end),
    { "//?/C:/x/.git", "//?/C:/.git" },
    "Windows: a drive in its device spelling"
  )
  same(
    asked(H, false, function()
      find_upward_dir({ ".git" }, "//server/share/x")
    end),
    { "//server/share/x/.git", "//server/share/.git", "//server/.git", "/.git" },
    "elsewhere the walk goes on to the root, as it did"
  )
  -- with a glob each folder is listed, under the name the walk has for it
  same(
    asked(H, true, function()
      find_upward_dir({ "*.rockspec" }, "//server/share/x")
    end),
    { "//server/share/x", "//server/share" },
    "Windows: a glob ends at the share too"
  )

  -- ── find_root: the chain walk, and where `skip_dirs` moves its start ───────
  do
    ---What a finder asks for from `from`; the queried path counts as a folder.
    local function walked(windows, opts, from)
      local found
      local seen = asked(H, windows, function()
        H.with_patched(vim.fn, "isdirectory", function()
          return 1
        end, function()
          found = require("lib.nvim.fs.find_root")(opts).find(from)
        end)
      end)
      eq(found, nil, "nothing is there")
      return seen
    end
    local chain = { markers = { ".git" }, cache_chain = true }
    local skipping = { markers = { ".git" }, cache_chain = true, skip_dirs = { "node_modules" } }
    same(
      walked(true, chain, "//server/share/x"),
      { "//server/share/x/.git", "//server/share/.git" },
      "Windows: the chain walk ends at the share"
    )
    same(
      walked(false, chain, "//server/share"),
      { "//server/share/.git", "//server/.git", "/.git" },
      "elsewhere the chain walk goes on"
    )
    same(
      walked(true, skipping, "//server/share/p/node_modules/x"),
      { "//server/share/p/.git", "//server/share/.git" },
      "Windows: skip_dirs starts above the folder, with both slashes"
    )
    same(
      walked(true, skipping, "//node_modules/share/x"),
      { "//node_modules/share/x/.git", "//node_modules/share/.git" },
      "Windows: a server is no folder to skip"
    )
    same(
      walked(true, skipping, "//server/node_modules/x"),
      {},
      "Windows: nothing above a share to start at"
    )
    same(
      walked(false, skipping, "/p/node_modules/x"),
      { "/p/.git", "/.git" },
      "an ordinary path as before"
    )
  end

  -- ── the plain names beside a glob whose listing has not come ───────────────
  same(
    asked(H, true, function()
      H.with_patched(matcher, "BUDGET_MS", 0, function()
        local names = { "*.rockspec", ".git" }
        matcher.holds(matcher.build(names), "//server/share/x", matcher.walk(), names)
      end)
    end),
    { "//server/share/x/.git" },
    "holds: a plain name asked beside an unlisted glob"
  )
  -- ── and the walk with `cache_chain`, which asks through the same helper ────
  same(
    asked(H, true, function()
      matcher.holds(matcher.build({ ".git" }), "//server/share/x", nil, { ".git" })
    end),
    { "//server/share/x/.git" },
    "holds: a set of plain names"
  )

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
