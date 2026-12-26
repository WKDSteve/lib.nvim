-- TESTS/unc_places_spec.lua -- places that only read keep the two slashes a UNC path starts with, and a share is a
-- root of its own for relpath. Stand-ins only: every look at the disk is replaced, no share is asked for.

return function(H)
  local eq, ok = H.eq, H.ok
  local matcher = require("lib.nvim.fs.find_upward_dir.matcher")
  local share = "//lib-far/share"

  ---`run` with the walk of Windows played and every look recorded.
  ---@return string[] looked
  local function looking(run)
    local looked = {}
    local function none(path)
      looked[#looked + 1] = path
      return nil
    end
    H.with_patched(matcher, "WINDOWS", true, function()
      H.with_patched(vim.uv, "fs_stat", none, function()
        H.with_patched(vim.uv, "fs_lstat", function(path)
          looked[#looked + 1] = path
          return { type = "directory" }
        end, run)
      end)
    end)
    return looked
  end

  -- data_classes: the file and the folder of the settings
  local classes = require("lib.nvim.data_classes")
  H.with_patched(matcher, "WINDOWS", true, function()
    local file = classes.path({ dir = share .. "/cfg" })
    ok(vim.startswith(file or "", share .. "/cfg/"), "data_classes.path: " .. tostring(file))
    local dir = classes.config_dir({ os = "windows", env = { APPDATA = share } })
    ok(vim.startswith(dir or "", share .. "/"), "data_classes.config_dir: " .. tostring(dir))
    dir = classes.config_dir({ os = "linux", env = { HOME = share } })
    ok(
      vim.startswith(dir or "", share .. "/.config/"),
      "data_classes.config_dir of HOME: " .. tostring(dir)
    )
    dir = classes.config_dir({ os = "macos", env = { HOME = share } })
    ok(
      vim.startswith(dir or "", share .. "/Library/Application Support/"),
      "data_classes.config_dir of macOS: " .. tostring(dir)
    )
  end)

  -- git.commit_ref: the repository below REPOS_DIR
  local looked = looking(function()
    H.with_patched(vim.env, "REPOS_DIR", share, function()
      require("lib.nvim.git.commit_ref").resolve_async(
        { repo = "lib-none", sha = "abc1234", text = "lib-none@abc1234" },
        { cache = false },
        function() end
      )
    end)
  end)
  local all = table.concat(looked, "\n")
  ok(all:find(share .. "/lib-none/.git", 1, true), "commit_ref: the root: " .. all)
  ok(all:find(share .. "/repos/lib-none/.git", 1, true), "commit_ref: repos below it: " .. all)

  -- git.is_skip_worktree: a relative path below the folder that was given
  looked = looking(function()
    require("lib.nvim.git").is_skip_worktree("a.txt", { dir = share .. "/repo" })
  end)
  eq(looked[#looked], share .. "/repo/a.txt", "git: the file in the share")

  -- relpath: a share shares no root with a local path or another share
  local relpath = require("lib.nvim.fs.relpath")
  ---@param windows boolean
  ---@param body fun()
  local function on(windows, body)
    H.with_patched(package.loaded, "lib.nvim.cross.platform.is_windows", function()
      return windows
    end, function()
      H.with_patched(vim.fn, "fnamemodify", function(path)
        return path
      end, body)
    end)
  end
  on(false, function()
    eq(relpath("//tmp/x/a.txt", "/tmp/x"), "a.txt", "relpath: outside Windows // is a plain path")
    eq(relpath("/tmp/x/a.txt", "//tmp/y"), "../x/a.txt", "relpath: and so is a // base")
    eq(relpath("//tmp/x", "//var/y"), "../../tmp/x", "relpath: no computers there")
  end)
  on(true, function()
    eq(
      relpath(share .. "/a/b.txt", "/a"),
      share .. "/a/b.txt",
      "relpath: share against a local path"
    )
    eq(relpath("/a/b.txt", share .. "/a"), "/a/b.txt", "relpath: local against a share")
    eq(relpath("//other/share/a", share .. "/a"), "//other/share/a", "relpath: another server")
    eq(relpath("//lib-far/two/a", share .. "/a"), "//lib-far/two/a", "relpath: another share")
    eq(relpath(share .. "/a/b.txt", share .. "/c"), "../a/b.txt", "relpath: within the share")
    eq(relpath("//LIB-FAR/Share/a/b.txt", share .. "/a"), "b.txt", "relpath: the case of the root")
    eq(
      relpath("//LIB-FAR/Share/x", share .. "/a"),
      "../x",
      "relpath: climbing, other case of the root"
    )
    eq(relpath("/a/b", "/a"), "b", "relpath: local as before")
  end)
end
