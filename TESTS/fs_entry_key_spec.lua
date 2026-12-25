-- TESTS/fs_entry_key_spec.lua — lib.nvim.fs.entry_key
--
-- The names Windows gives are made up here, with a made-up disk, so that they are checked on every system. The last part
-- has a real folder and a real link and asks for nothing that depends on how Neovim names a buffer.

return function(H)
  local eq, ok = H.eq, H.ok
  local entry_key = require("lib.nvim.fs.entry_key")
  local uv = vim.uv or vim.loop

  eq(type(entry_key), "function", "entry_key: module is a function")

  -- ------------------------------------------------------- a made-up disk

  -- what exists, by its name in lower case, and what it really is
  local DISK = {
    ["c:/"] = "C:\\",
    ["c:/real"] = "C:\\Real",
    ["c:/link"] = "C:\\Real",
    ["c:/link/."] = "C:\\Real",
    ["c:/link/a.md"] = "C:\\Real\\a.md",
    ["c:/link/ln.md"] = "C:\\Elsewhere\\target.md",
    ["c:/link/sub"] = "C:\\Real\\sub",
    ["/"] = "/",
    ["/link"] = "/real",
    ["/link/ln.md"] = "/elsewhere/target.md",
  }

  ---@param fn fun(looks: string[])
  local function with_disk(fn)
    local realpath, looks = uv.fs_realpath, {}
    uv.fs_realpath = function(path)
      looks[#looks + 1] = path
      local key = path:gsub("\\", "/"):lower()
      return DISK[key]
    end
    local ran, err = pcall(fn, looks)
    uv.fs_realpath = realpath
    if not ran then
      error(err, 0)
    end
  end

  with_disk(function()
    for _, case in ipairs({
      { [[C:\link\a.md]], "C:/Real/a.md", "a buffer name of Windows" },
      { "C:/link/a.md", "C:/Real/a.md", "forward slashes" },
      { [[c:\link/a.md]], "C:/Real/a.md", "mixed, another case of the drive" },
      { [[c:\LINK\a.md]], "C:/Real/a.md", "the folder gets the case that is on disk" },
      { [[C:\Real\a.md]], "C:/Real/a.md", "the real name" },
      { [[C:\link\A.md]], "C:/Real/A.md", "the entry keeps its case" },
      { [[C:\link\sub\]], "C:/Real/sub", "a separator at the end" },
      { [[C:\link\\a.md]], "C:/Real/a.md", "two separators" },
      { [[c:\a.md]], "C:/a.md", "in the root of a drive" },
      { "/a.md", "/a.md", "in the root" },
      { [[c:\]], "C:/", "a drive" },
      { "/", "/", "the root" },
      { "/link/a.md", "/real/a.md", "behind a link" },
      { [[C:\link\new.md]], "C:/Real/new.md", "a file that is not there yet" },
      { [[C:\link\new\x\a.md]], "C:/Real/new/x/a.md", "folders that are not there yet" },
      { "/link/new/a.md", "/real/new/a.md", "a folder that is not there yet" },
      { [[C:\link\ln.md]], "C:/Real/ln.md", "an entry that is a link" },
      { "/link/ln.md", "/real/ln.md", "an entry that is a link, elsewhere" },
      { [[C:\link\$HOME.md]], "C:/Real/$HOME.md", "a variable is a name" },
      { [[C:\link\.]], "C:/Real", "a dot names the folder" },
    }) do
      eq(entry_key(case[1]), case[2], "entry_key: " .. case[3] .. ": " .. case[1])
    end
  end)

  -- ------------------------------------- unchanged, and nothing looked at

  with_disk(function(looks)
    for _, name in ipairs({
      "//server/share/a.md",
      [[\\server\share\a.md]],
      [[\/server/share\a.md]],
      [[\\?\C:\link\a.md]],
      "oil:///link/a.md",
      "oil://C:/link/a.md",
      "term://~//1:bash",
      "file:///link/a.md",
      "link/a.md",
      "./link/a.md",
      "../link/a.md",
      "~/link/a.md",
      "a.md",
      "C:a.md",
      "C:",
      "",
    }) do
      eq(entry_key(name, {}), name, "entry_key: unchanged: " .. name)
    end
    eq(entry_key(nil --[[@as string]]), "", "entry_key: no name")
    eq(#looks, 0, "entry_key: nothing was looked at: " .. table.concat(looks, " "))
  end)

  -- outside Windows a backslash is part of a name: never another folder
  if vim.fn.has("win32") == 0 then
    with_disk(function(looks)
      eq(entry_key([[/link/a\b.md]]), [[/real/a\b.md]], "entry_key: a backslash in the entry")
      looks[1] = nil
      eq(entry_key([[/link\sub/a.md]]), [[/link\sub/a.md]], "entry_key: one in the folder")
      eq(#looks, 0, "entry_key: such a folder is not looked at")
    end)
  end

  -- ---------------------------------------------------- the caller's memo

  with_disk(function(looks)
    local folders = {}
    eq(entry_key([[C:\link\a.md]], folders), "C:/Real/a.md", "memo: the first file")
    local first = #looks
    ok(first > 0, "memo: the first file of a folder is a look")
    eq(entry_key([[C:\link\b.md]], folders), "C:/Real/b.md", "memo: the second file")
    eq(entry_key("C:/link/c.md", folders), "C:/Real/c.md", "memo: with other separators")
    eq(#looks, first, "memo: no look for the other files of the folder")
    eq(entry_key([[C:\link\b.md]]), "C:/Real/b.md", "memo: without the table")
    eq(#looks, first + 1, "memo: the module itself remembers nothing")
    entry_key([[C:\link\b.md]], {})
    eq(#looks, first + 2, "memo: another table knows nothing")
    entry_key([[c:\a.md]], folders)
    local root = #looks
    eq(entry_key([[c:\b.md]], folders), "C:/b.md", "memo: the root of a drive")
    eq(#looks, root, "memo: the root is remembered as well")
  end)

  -- ---------------------------------------- a real folder, a real link

  local base = vim.fn.tempname()
  vim.fn.mkdir(base .. "/real/sub", "p")
  local real, link = base .. "/real", base .. "/link"
  vim.fn.writefile({ "x" }, real .. "/a.md")
  local linked, why = uv.fs_symlink(real, link, { dir = true, junction = true })
  if not linked then
    print("n/a  this system lets the account make no link to a folder: " .. tostring(why))
    vim.fn.delete(base, "rf")
    return
  end
  local bufs = {}
  local ran, err = pcall(function()
    local want = require("lib.nvim.fs.normkey")(real)
    for _, tail in ipairs({ "/a.md", "/new.md", "/new/deep/x.md", "/sub" }) do
      eq(entry_key(link .. tail), want .. tail, "real link: through it" .. tail)
      eq(entry_key(real .. tail), want .. tail, "real link: the real name" .. tail)
    end
    eq(entry_key(link), entry_key(base .. "/link"), "real link: the link is an entry")
    ok(entry_key(link) ~= entry_key(real), "real link: and not the folder it leads to")
    -- whatever name Neovim gives the buffer
    for _, dir in ipairs({ link, real }) do
      local buf = vim.fn.bufadd(dir .. "/a.md")
      bufs[#bufs + 1] = buf
      eq(entry_key(vim.api.nvim_buf_get_name(buf)), want .. "/a.md", "real link: a buffer")
    end
    -- the system may refuse a link to a file
    if uv.fs_symlink(real .. "/a.md", real .. "/ln.md") then
      eq(entry_key(link .. "/ln.md"), want .. "/ln.md", "real link: a file that is a link")
    else
      print("n/a  this system lets the account make no link to a file")
    end
  end)
  for _, buf in ipairs(bufs) do
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  if not uv.fs_unlink(link) then
    uv.fs_rmdir(link)
  end
  vim.fn.delete(base, "rf")
  if not ran then
    error(err, 0)
  end
end
