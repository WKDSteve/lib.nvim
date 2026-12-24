-- TESTS/complete_path_windows_spec.lua — the Windows rules of lib.nvim.fs.complete_path
--
-- The core gets the system and the directory reader handed in, so a made-up Windows file system does,
-- on every system. Candidates are compared with "/" for every separator.

return function(H)
  local eq = H.eq
  local core = require("lib.nvim.fs.complete_path.core")

  -- the current directory is C:/work/cur; on drive D it is D:/dcur
  local dirs = {
    "C:/work/cur/my dir/in ner/last",
    "C:/work/cur/my dir/ lead/deep",
    "C:/work/cur/sub/ lead/x y",
    "C:/work/cur/sub/plain",
    "C:/work/cur/a b c",
    "C:/work/cur/both/ one",
    "C:/work/cur/both one",
    "C:/work/cur/xylo",
    "C:/xroot/in root",
    "C:/work/other/$LIB_CP_SPEC dir/x y",
    "C:/work/other/a $LIB_CP_SPEC b/c d",
    "C:/work/other/%LIB_CP_SPEC% e/f g",
    "C:/work/other/in/$LIB_CP_SPEC/h i",
    "D:/dcur/data",
    "D:/droot",
    "//server/share/pub lic/x",
  }
  local files = { "C:/work/cur/x.txt", "C:/work/cur/my dir/file one.txt" }

  local tree = {}
  local function put(path, kind)
    local parent, name = path:match("^(.*)/([^/]+)$")
    if not parent or parent == "" or parent == "/" then
      return
    end
    tree[parent:lower()] = tree[parent:lower()] or {}
    if not tree[parent:lower()][name] then
      tree[parent:lower()][name] = kind
      put(parent, "directory")
    end
    if kind == "directory" then
      tree[path:lower()] = tree[path:lower()] or {}
    end
  end
  for _, path in ipairs(dirs) do
    put(path, "directory")
  end
  for _, path in ipairs(files) do
    put(path, "file")
  end

  local asked = {}
  local cwd = { c = "C:/work/cur", d = "D:/dcur" }
  --- `path` as Windows resolves it, without a separator at the end.
  local function absolute(path)
    path = path:gsub("\\", "/")
    if path:sub(1, 2) == "//" then
      return "//" .. path:sub(3):gsub("/+", "/"):gsub("/$", "")
    end
    local drive, rest = path:match("^(%a):(.*)$")
    drive, rest = (drive or "c"):lower(), rest or path
    if rest:sub(1, 1) ~= "/" then
      assert(cwd[drive], "no such drive")
      rest = cwd[drive]:sub(3) .. "/" .. rest
    end
    local parts = {}
    for part in rest:gmatch("[^/]+") do
      if part == ".." then
        parts[#parts] = nil
      elseif part ~= "." then
        parts[#parts + 1] = part
      end
    end
    return drive .. ":" .. (#parts > 0 and "/" .. table.concat(parts, "/") or "")
  end
  local env = {
    windows = true,
    fold = string.lower,
    read = function(dir)
      asked[#asked + 1] = dir
      -- the bare drive is a device, not a directory
      if dir:find("^%a:$") or dir:find("^[Qq]:") then
        return nil
      end
      local names = tree[absolute(dir):lower()]
      if not names then
        return nil
      end
      local out = {}
      for name, kind in pairs(names) do
        out[#out + 1] = { name = name, kind = kind }
      end
      return out
    end,
    kind = function()
      return nil
    end,
  }

  local function complete(lead, dirs_only)
    return core.complete(lead, setmetatable({ dirs_only = dirs_only or false }, { __index = env }))
  end
  local function check(lead, want, label)
    local got = table.concat(complete(lead), "|"):gsub("\\", "/")
    eq(got, want, ("windows: %s (%s)"):format(lead, label))
  end

  -- ------------------------------------------------ the cut

  for lead, want in pairs({
    ["C:"] = "C:|",
    ["C:x"] = "C:|x",
    ["C:\\"] = "C:\\|",
    ["C:/"] = "C:/|",
    ["C:sub\\x"] = "C:sub\\|x",
    ["C:\\a/b\\c"] = "C:\\a/b\\|c",
    ["\\x"] = "\\|x",
    ["\\\\server\\share\\"] = "\\\\server\\share\\|",
    ["x"] = "|x",
    ["ab:x"] = "|ab:x",
  }) do
    eq(table.concat({ core.split(lead, true) }, "|"), want, "windows: split " .. lead)
  end
  eq(table.concat({ core.split("C:x", false) }, "|"), "|C:x", "elsewhere: C:x is a name")
  eq(table.concat({ core.split("a\\b/c", false) }, "|"), "a\\b/|c", "elsewhere: so is a\\b")

  -- ------------------------------------------------ drives and roots

  check("C:", "C:/|C:a b c/|C:both/|C:both one/|C:my dir/|C:sub/|C:x.txt|C:xylo/", "root, and here")
  check("C:x", "C:x.txt|C:xylo/", "from the current directory of the drive, not its root")
  check("C:sub\\pl", "C:sub/plain/", "further down from there")
  check("C:my d", "C:my dir/", "with a blank")
  check("D:", "D:/|D:data/", "another drive")
  check("D:da", "D:data/", "another drive")
  check("Q:", "", "a drive that is not there")
  check("Q:x", "", "a drive that is not there")
  check("C:\\", "C:/work/|C:/xroot/", "the root")
  check("C:/", "C:/work/|C:/xroot/", "the root")
  check("c:\\WORK\\O", "c:/WORK/other/", "letter case does not count")
  check("\\x", "/xroot/", "the root of the current drive")
  check("\\xroot\\in", "/xroot/in root/", "the root of the current drive")
  check("\\\\server\\share\\", "//server/share/pub lic/", "a share")
  check("//server/share\\pub", "//server/share/pub lic/", "a share")
  check("\\\\server\\share\\pub lic\\", "//server/share/pub lic/x/", "a share")
  check("C:\\work/cur\\sub/pl", "C:/work/cur/sub/plain/", "mixed separators")
  check(
    "C:/work\\cur/",
    "C:/work/cur/a b c/|C:/work/cur/both/|C:/work/cur/both one/|C:/work/cur/my dir/|C:/work/cur/sub/|C:/work/cur/x.txt|C:/work/cur/xylo/",
    "mixed separators"
  )
  for _, dir in ipairs(asked) do
    eq(dir:find("^%a:$"), nil, "windows: the bare drive is never listed")
  end

  -- ------------------------------------------------ `\ `

  check("my\\ d", "my dir/", "a blank")
  check("a\\ b\\ c", "a b c/", "two blanks")
  check("C:\\work\\cur\\my\\ dir\\in", "C:/work/cur/my dir/in ner/", "a blank among separators")
  check(
    "C:/work\\cur\\my\\ dir\\in\\ ner\\",
    "C:/work/cur/my dir/in ner/last/",
    "blanks among separators"
  )
  check("C:my\\ dir\\f", "C:my dir/file one.txt", "a blank behind a drive")
  check("\\\\server\\share\\pub\\ l", "//server/share/pub lic/", "a blank on a share")
  check("sub\\ ", "sub/ lead/", "a separator before a name that starts with a blank")
  check("sub\\ lead\\", "sub/ lead/x y/", "a separator, and on")
  check("sub\\ lead\\x\\ y", "sub/ lead/x y/", "a separator, then a blank")
  check("my\\ dir\\ lead\\", "my dir/ lead/deep/", "a blank, then a separator")
  check("C:\\work\\cur\\my\\ dir\\ l", "C:/work/cur/my dir/ lead/", "a blank, then a separator")
  check("both\\ one", "both one/", "the blank wins where both exist")
  check("sub\\ nothing", "", "neither")

  -- ------------------------------------------------ a name with a variable in it that is set

  local saved = vim.env.LIB_CP_SPEC
  vim.env.LIB_CP_SPEC = "D:/dcur"
  cwd.c = "C:/work/other"
  check("$LIB_CP_SPEC d", "$LIB_CP_SPEC dir/", "part of a name")
  check("$LIB_CP_SPEC dir\\", "$LIB_CP_SPEC dir/x y/", "part of a folder's name")
  check("$LIB_CP_SPEC\\ dir\\x\\ y", "$LIB_CP_SPEC dir/x y/", "... with escaped blanks")
  check("a\\ $LIB_CP_SPEC\\ b\\", "a $LIB_CP_SPEC b/c d/", "in the middle of it")
  check("%LIB_CP_SPEC%\\ e\\f", "%LIB_CP_SPEC% e/f g/", "the other spelling")
  check("in\\$LIB_CP_SPEC\\h", "in/$LIB_CP_SPEC/h i/", "the whole name, further back")
  check("$LIB_CP_SPEC\\da", "D:/dcur/data/", "the variable itself, at the start")

  -- ------------------------------------------------ a candidate, escaped as usercmd does, goes on

  local function walk(start, seen)
    for _, cand in ipairs(complete(start, true)) do
      local key = absolute(cand):lower()
      if not seen[key] then
        seen[key] = true
        walk((cand:gsub(" ", "\\ ")), seen)
      end
    end
    return seen
  end
  for _, start in ipairs({
    "C:\\work\\cur\\",
    "C:\\",
    "C:/",
    "C:",
    "",
    "\\",
    "\\\\server\\share\\",
    "D:",
  }) do
    local seen = walk(start, {})
    local missing = {}
    local base = absolute(start == "C:" and "C:\\" or start == "D:" and "D:\\" or start):lower()
    for path in pairs(tree) do
      if path:sub(1, #base + 1) == base .. "/" and not seen[path] then
        missing[#missing + 1] = path
      end
    end
    eq(
      table.concat(missing, ", "),
      "",
      "windows: every folder is reached Tab by Tab from " .. start
    )
  end
  cwd.c = "C:/work/cur"
  vim.env.LIB_CP_SPEC = saved
  eq(complete("SUB\\", true)[1], "SUB\\ lead\\", "windows: the typed separator is kept")
end
