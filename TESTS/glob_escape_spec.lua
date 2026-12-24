-- TESTS/glob_escape_spec.lua — lib.nvim.fs.glob_escape
--
-- The property under test is the one a caller needs: globbing through the
-- escaped root finds the files of that folder, all of them and no others. So
-- the names below are real folders side by side, not expected strings; only
-- the Windows branch, which must not add a backslash, is checked as a string.

return function(H)
  local eq, ok = H.eq, H.ok

  local glob_escape = require("lib.nvim.fs.glob_escape")
  local globbable = require("lib.nvim.fs.globbable")

  eq(glob_escape(""), "", "glob_escape: empty string in, empty string out")
  eq(glob_escape(nil), "", "glob_escape: non-string in, empty string out")
  eq(glob_escape("/a b/c-d.e"), "/a b/c-d.e", "glob_escape: an ordinary path stays as it is")

  -- ------------------------------------------------------------ on Windows

  local platform = "lib.nvim.cross.platform.is_windows"
  local module = "lib.nvim.fs.glob_escape"
  local real_platform = package.loaded[platform]
  package.loaded[platform] = function()
    return true
  end
  package.loaded[module] = nil
  local on_windows = require(module)
  package.loaded[platform] = real_platform
  package.loaded[module] = glob_escape
  eq(on_windows("C:\\a\\[x]"), "C:\\a\\[x]", "glob_escape: on Windows the backslash is a separator")
  eq(on_windows("C:/a/{b,c}"), "C:/a/{b,c}", "glob_escape: ... and none is added")

  if vim.fn.has("win32") == 1 then
    return
  end

  -- --------------------------------------------- real folders, side by side

  local names = {
    "app [x] old",
    "[x]",
    "x",
    "{a,b}",
    "a",
    "b",
    "a*b",
    "a?b",
    "a-b",
    "with space",
    "a,b",
    "$HOME",
    "`echo a`",
    "back\\slash",
    "back\\[x]",
    "a~b",
  }
  local base = vim.fn.tempname()
  for _, name in ipairs(names) do
    vim.fn.mkdir(base .. "/" .. name .. "/sub", "p")
    vim.fn.writefile({}, base .. "/" .. name .. "/f.txt")
    vim.fn.writefile({}, base .. "/" .. name .. "/sub/g.txt")
  end

  for _, name in ipairs(names) do
    -- the temp folder may be a link (macOS): globbable resolves it for a name with `~`
    local root = globbable(base .. "/" .. name)
    local want = { root .. "/f.txt", root .. "/sub/g.txt" }
    local by_glob = vim.fn.glob(glob_escape(root) .. "/**/*.txt", false, true)
    local by_globpath = vim.fn.globpath(glob_escape(root), "**/*.txt", false, true)
    table.sort(by_glob)
    table.sort(by_globpath)
    eq(table.concat(by_glob, "\n"), table.concat(want, "\n"), "glob_escape: glob in " .. name)
    eq(
      table.concat(by_globpath, "\n"),
      table.concat(want, "\n"),
      "glob_escape: globpath in " .. name
    )
  end

  -- control: without it the same folder is empty for glob, the reason this exists
  eq(
    #vim.fn.glob(globbable(base .. "/app [x] old") .. "/**/*.txt", false, true),
    0,
    "globbable alone: [x] in a name is read as a pattern"
  )
  ok(
    vim.uv.fs_stat(glob_escape(base .. "/[x]")) == nil,
    "glob_escape: the result is a pattern, not a path"
  )

  vim.fn.delete(base, "rf")
end
