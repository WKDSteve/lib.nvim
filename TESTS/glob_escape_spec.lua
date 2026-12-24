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
  eq(on_windows("C:\\a\\[x]"), "C:\\a\\[[]x]", "glob_escape: on Windows [ becomes a class")
  eq(on_windows("C:/$A/b$c"), "C:/[$]A/b[$]c", "glob_escape: ... so does $")
  eq(on_windows("`a b`/c"), "[`]a b[`]/c", "glob_escape: ... and the backtick")
  eq(on_windows("C:\\a\\{b,c}"), "C:\\a\\{b,c}", "glob_escape: ... the rest stays as it is")

  eq(on_windows("%A%/b"), "[%]A%/b", "glob_escape: ... a leading % becomes a class")
  eq(on_windows("#1/b"), "[#]1/b", "glob_escape: ... and a leading #")
  eq(on_windows("C:/%A%/#1"), "C:/%A%/#1", "glob_escape: ... elsewhere they are plain")

  local windows = vim.fn.has("win32") == 1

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
    "$LIB_GLOB_ESCAPE",
    "x$LIB_GLOB_ESCAPE",
    "other",
    "a`b",
    "%LIB_GLOB_ESCAPE%",
    "%",
    "#1",
    "<cfile>",
  }
  if windows then -- no such names there
    names = vim.tbl_filter(function(name)
      return not name:find("[*?\\<>]")
    end, names)
  end
  vim.env.LIB_GLOB_ESCAPE = "other"
  local base = vim.fn.tempname()
  for _, name in ipairs(names) do
    vim.fn.mkdir(base .. "/" .. name .. "/sub", "p")
    vim.fn.writefile({}, base .. "/" .. name .. "/f.txt")
    vim.fn.writefile({}, base .. "/" .. name .. "/sub/g.txt")
  end

  for _, name in ipairs(names) do
    -- the temp folder may be a link (macOS): globbable resolves it for a name with `~`
    local root = globbable(base .. "/" .. name)
    local want = table.concat({ root .. "/f.txt", root .. "/sub/g.txt" }, "\n")
    if windows then
      want = want:gsub("\\", "/")
    end
    local function found(list)
      if windows then
        for i, path in ipairs(list) do
          list[i] = path:gsub("\\", "/")
        end
      end
      table.sort(list)
      return table.concat(list, "\n")
    end
    eq(
      found(vim.fn.glob(glob_escape(root) .. "/**/*.txt", false, true)),
      want,
      "glob_escape: glob in " .. name
    )
    if not (windows and name:find(",", 1, true)) then -- `globpath` splits there, see the README
      eq(
        found(vim.fn.globpath(glob_escape(root), "**/*.txt", false, true)),
        want,
        "glob_escape: globpath in " .. name
      )
    end
  end

  -- a relative root: a name may begin with what stands for the current file
  local before = vim.fn.getcwd()
  vim.fn.chdir(base)
  local previous, current = vim.api.nvim_get_current_buf(), vim.api.nvim_create_buf(false, false)
  vim.api.nvim_buf_set_name(current, base .. "/other/f.txt")
  vim.api.nvim_set_current_buf(current)
  local relative = {}
  for _, name in ipairs({ "%LIB_GLOB_ESCAPE%", "%", "#1", "<cfile>", "x" }) do
    if vim.tbl_contains(names, name) then
      local by_glob = vim.fn.glob(glob_escape(name) .. "/*.txt", false, true)
      local by_globpath = vim.fn.globpath(glob_escape(name), "*.txt", false, true)
      relative[#relative + 1] = { name, by_glob, by_globpath }
    end
  end
  vim.api.nvim_set_current_buf(previous)
  vim.api.nvim_buf_delete(current, { force = true })
  vim.fn.chdir(before)
  for _, r in ipairs(relative) do
    for _, list in ipairs({ r[2], r[3] }) do
      eq(
        (table.concat(list, "\n"):gsub("\\", "/")),
        r[1] .. "/f.txt",
        "glob_escape: the relative root " .. r[1]
      )
    end
  end
  vim.env.LIB_GLOB_ESCAPE = nil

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
