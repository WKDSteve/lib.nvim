-- TESTS/fs_literal_dir_spec.lua -- lib.nvim.fs.literal.dir: `vim.fs.dir` for a real name. A folder
-- called `$NAME` or `~` is listed, not the one the variable or the home folder stands for; on a
-- plain tree the answers are those of `vim.fs.dir`, in the same order.

return function(H)
  local eq = H.eq
  local literal = require("lib.nvim.fs.literal")
  local uv = vim.uv

  local base = vim.fs.normalize(H.tmpfile("-literal-dir"), { expand_env = false })

  ---@param path string
  local function mkdir(path)
    assert(uv.fs_mkdir(path, 448), "mkdir " .. path)
  end
  ---@param path string
  local function touch(path)
    local fd = assert(uv.fs_open(path, "w", 420))
    uv.fs_close(fd)
  end

  ---Everything an iterator yields, as "name type" in its order.
  ---@param iterator fun(): string?, string?
  ---@return string
  local function take(iterator)
    local out = {}
    for name, kind in iterator do
      out[#out + 1] = name .. " " .. tostring(kind)
    end
    return table.concat(out, ", ")
  end
  ---@param iterator fun(): string?, string?
  ---@return string
  local function sorted(iterator)
    local out = vim.split(take(iterator), ", ", { plain = true })
    table.sort(out)
    return table.concat(out, ", ")
  end

  mkdir(base)
  -- the names with "$" and "~", each beside the folder it must not turn into
  mkdir(base .. "/names")
  mkdir(base .. "/names/$LIB_DIR_SPEC")
  touch(base .. "/names/$LIB_DIR_SPEC/own.txt")
  mkdir(base .. "/names/$LIB_DIR_SPEC/$LIB_DIR_SPEC")
  touch(base .. "/names/$LIB_DIR_SPEC/$LIB_DIR_SPEC/deep.txt")
  mkdir(base .. "/names/~")
  touch(base .. "/names/~/tilde.txt")
  mkdir(base .. "/names/other")
  touch(base .. "/names/other/foreign.txt")
  -- a plain tree
  mkdir(base .. "/plain")
  touch(base .. "/plain/b.txt")
  touch(base .. "/plain/A.txt")
  mkdir(base .. "/plain/sub")
  touch(base .. "/plain/sub/c.txt")
  mkdir(base .. "/plain/sub/deeper")
  touch(base .. "/plain/sub/deeper/d.txt")
  mkdir(base .. "/plain/empty")
  mkdir(base .. "/plain/z")
  touch(base .. "/plain/z/e.txt")

  local cwd = assert(uv.cwd())
  vim.env.LIB_DIR_SPEC = "other"
  local passed, err = pcall(H.with_patched, uv, "os_homedir", function()
    return base .. "/names/other"
  end, function()
    local own = "$LIB_DIR_SPEC directory, own.txt file"
    local folder = base .. "/names/$LIB_DIR_SPEC"
    eq(sorted(literal.dir(folder)), own, "$NAME: its own entries")
    eq(
      sorted(literal.dir(folder, { depth = 2 })),
      "$LIB_DIR_SPEC directory, $LIB_DIR_SPEC/deep.txt file, own.txt file",
      "$NAME in $NAME, with depth"
    )
    eq(sorted(literal.dir(folder .. "/$LIB_DIR_SPEC")), "deep.txt file", "$NAME one level down")
    local all = sorted(literal.dir(base .. "/names", { depth = 3 }))
    H.ok(all:find("$LIB_DIR_SPEC/$LIB_DIR_SPEC/deep.txt file", 1, true), "$NAME below: " .. all)
    H.ok(all:find("~/tilde.txt file", 1, true), "~ below: " .. all)

    assert(uv.chdir(base .. "/names"))
    eq(sorted(literal.dir("$LIB_DIR_SPEC")), own, "$NAME as a relative path")
    eq(sorted(literal.dir("~")), "tilde.txt file", "~ is a folder of the cwd")
    eq(sorted(literal.dir("~", { depth = 2 })), "tilde.txt file", "~ with depth")
    eq(sorted(literal.dir("./~")), "tilde.txt file", "./~")
    assert(uv.chdir(cwd))

    -- the same answers as `vim.fs.dir` where there is nothing to expand
    local plain = base .. "/plain"
    local function same(path, opts, what)
      eq(take(literal.dir(path, opts)), take(vim.fs.dir(path, opts)), what)
    end
    same(plain, nil, "no options")
    same(plain, { depth = 1 }, "depth 1")
    same(plain, { depth = 0 }, "depth 0")
    same(plain, { depth = 2 }, "depth 2")
    same(plain, { depth = math.huge }, "every level")
    same(plain .. "/", { depth = 3 }, "a trailing slash")
    same(plain .. "/sub/../.", { depth = 3 }, "dot segments")
    same(plain .. "/missing", nil, "a missing folder")
    same(plain .. "/missing", { depth = 3 }, "a missing folder, with depth")
    same(plain .. "/b.txt", nil, "a file")
    same("", nil, "an empty path")
    assert(uv.chdir(plain))
    same(".", { depth = 3 }, "the cwd")
    same("sub", { depth = 3 }, "a relative path")
    assert(uv.chdir(cwd))
    H.ok(take(literal.dir(plain, { depth = 3 })):find("sub/deeper/d.txt file", 1, true), "walked")

    local asked = {}
    local skipping = {
      depth = 3,
      skip = function(name)
        asked[#asked + 1] = name
        return name ~= "sub"
      end,
    }
    local mine = take(literal.dir(plain, skipping))
    local mine_asked = table.concat(asked, ",")
    asked = {}
    eq(mine, take(vim.fs.dir(plain, skipping)), "skip")
    eq(mine_asked, table.concat(asked, ","), "skip: asked with the same names")
    H.ok(not mine:find("sub/", 1, true), "skip: false leaves the folder out")

    for _, depth in ipairs({ 1, 2 }) do
      local mine_end = literal.dir(plain .. "/empty", { depth = depth })
      local theirs_end = vim.fs.dir(plain .. "/empty", { depth = depth })
      eq(select("#", mine_end()), select("#", theirs_end()), "the end, depth " .. depth)
      eq(pcall(mine_end), pcall(theirs_end), "asked after the end, depth " .. depth)
    end
    H.ok(not pcall(literal.dir, 1), "a path that is no string")
    H.ok(not pcall(literal.dir, plain, { depth = "2" }), "a depth that is no number")

    -- a link to a folder: listed, walked with `follow` only
    mkdir(base .. "/linked")
    local linked, link_err =
      uv.fs_symlink(base .. "/plain/sub", base .. "/linked/to_sub", { dir = true, junction = true })
    if not linked then
      H.skipped("follow", "no link on this host: " .. tostring(link_err))
    else
      local root = base .. "/linked"
      same(root, { depth = 3 }, "a link, not followed")
      -- 0.12 is the model: an older `vim.fs.dir` is not asked about `follow`
      if vim.fn.has("nvim-0.12") == 1 then
        same(root, { depth = 3, follow = true }, "a link, followed")
      end
      local followed = take(literal.dir(root, { depth = 3, follow = true }))
      H.ok(followed:find("to_sub/deeper/d.txt file", 1, true), "follow: " .. followed)
      H.ok(not take(literal.dir(root, { depth = 3 })):find("to_sub/", 1, true), "no follow")
    end

    -- below a UNC root both leading slashes stay, and an entry without a kind is asked with lstat
    -- (stand-ins: nothing on a network is touched)
    local seen = {}
    local tree = { ["//srv/share"] = { "a" }, ["//srv/share/a"] = { "f" } }
    H.with_patched(uv, "fs_scandir", function(path)
      seen[#seen + 1] = "scan " .. path
      return { names = vim.list_extend({}, tree[path] or {}) }
    end, function()
      H.with_patched(uv, "fs_scandir_next", function(handle)
        return table.remove(handle.names, 1)
      end, function()
        H.with_patched(uv, "fs_lstat", function(path)
          seen[#seen + 1] = "lstat " .. path
          return { type = path:sub(-2) == "/a" and "directory" or "file" }
        end, function()
          eq(take(literal.dir("//srv/share", { depth = 2 })), "a directory, a/f file", "UNC")
        end)
      end)
    end)
    eq(
      table.concat(seen, "; "),
      "scan //srv/share; lstat //srv/share/a; scan //srv/share/a; lstat //srv/share/a/f",
      "UNC: the paths asked"
    )
  end)
  uv.chdir(cwd)
  vim.env.LIB_DIR_SPEC = nil
  if not passed then
    error(err, 0)
  end
end
