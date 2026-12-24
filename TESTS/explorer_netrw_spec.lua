-- TESTS/explorer_netrw_spec.lua -- the netrw adapter of lib.nvim.explorer returns a whole file name, spaces
-- included, in every list style. Runs netrw itself on a temporary directory.
return function(H)
  local eq, ok = H.eq, H.ok
  local explorer = require("lib.nvim.explorer")
  explorer.reset()

  if not pcall(vim.cmd, "packadd netrw") then
    vim.cmd("runtime plugin/netrwPlugin.vim")
  end
  if vim.fn.exists(":Explore") ~= 2 then
    print("n/a  netrw is not available")
    return
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/a sub dir", "p")
  local names = {
    "a file with spaces.txt",
    "b.txt",
    "c long name " .. ("x "):rep(20) .. "end.txt",
    -- the long style separates name and size by two blanks, as this name does
    "d  two  blanks.txt",
  }
  for _, name in ipairs(names) do
    vim.fn.writefile({ "x" }, dir .. "/" .. name)
  end

  local saved = {}
  local function set(key, value)
    saved[key] = { vim.g[key] }
    vim.g[key] = value
  end
  set("netrw_dirhistmax", 0) -- no history file
  set("netrw_banner", 1)
  set("netrw_keepdir", 1)

  local columns = vim.o.columns
  vim.o.columns = 200

  local function path_at(text, col)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    ok(vim.fn.search("\\V" .. text, "cW") > 0, "listed: " .. text)
    if col then
      local at = vim.api.nvim_win_get_cursor(0)
      vim.api.nvim_win_set_cursor(0, { at[1], at[2] + col })
    end
    return (explorer.current_path(0) or ""):gsub("\\", "/")
  end

  local done, err = pcall(function()
    for style, label in pairs({ [0] = "thin", [1] = "long", [2] = "wide", [3] = "tree" }) do
      set("netrw_liststyle", style)
      -- netrw keeps the style in a window variable: a new tab per style, or all four run the first one
      vim.cmd("tabnew")
      vim.cmd("silent Explore " .. vim.fn.fnameescape(dir))
      eq(vim.bo.filetype, "netrw", label .. ": a netrw buffer")
      eq(vim.w.netrw_liststyle, style, label .. ": listed in this style")
      local curdir = vim.b.netrw_curdir:gsub("\\", "/"):gsub("/$", "")
      for _, name in ipairs(names) do
        eq(path_at(name), curdir .. "/" .. name, label .. ": " .. name)
        eq(path_at(name, #name - 1), curdir .. "/" .. name, label .. ": cursor at its end")
      end
      eq(path_at("a sub dir/"), curdir .. "/a sub dir/", label .. ": a directory")
      vim.cmd("silent bwipeout!")
      if #vim.api.nvim_list_tabpages() > 1 then
        vim.cmd("tabclose")
      end
    end

    -- tree style: an entry inside expanded folders carries all of them, not only the listed directory
    vim.fn.mkdir(dir .. "/a sub dir/inner", "p")
    vim.fn.writefile({ "x" }, dir .. "/a sub dir/mid.txt")
    vim.fn.writefile({ "x" }, dir .. "/a sub dir/inner/deep file.txt")
    vim.fn.mkdir(dir .. "/z other", "p")
    vim.fn.writefile({ "x" }, dir .. "/z other/last.txt")
    set("netrw_liststyle", 3)
    vim.cmd("tabnew")
    -- netrw on Windows only keeps its tree top for a path with forward slashes
    vim.cmd("silent Explore " .. vim.fn.fnameescape((dir:gsub(string.char(92), "/"))))
    local top = vim.b.netrw_curdir:gsub("\\", "/"):gsub("/$", "")
    local function open(text)
      path_at(text)
      vim.cmd('silent execute "normal \\<CR>"')
    end
    open("a sub dir/")
    open("inner/")
    open("z other/")
    for text, want in pairs({
      ["deep file.txt"] = "/a sub dir/inner/deep file.txt",
      ["inner/"] = "/a sub dir/inner/",
      ["mid.txt"] = "/a sub dir/mid.txt",
      ["a sub dir/"] = "/a sub dir/",
      ["last.txt"] = "/z other/last.txt",
      ["b.txt"] = "/b.txt",
    }) do
      eq(path_at(text), top .. want, "expanded tree: " .. text)
    end
    eq(
      path_at("\\^" .. vim.fn.fnamemodify(top, ":t") .. "/"),
      top .. "/",
      "expanded tree: the top line"
    )
    vim.cmd("silent bwipeout!")
    if #vim.api.nvim_list_tabpages() > 1 then
      vim.cmd("tabclose")
    end

    -- the decorations netrw takes off a name, and the banner
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      '" banner',
      "my link@\t --> target",
      "| | run me*",
      "│ deeper one",
    })
    vim.bo[buf].filetype = "netrw"
    vim.b[buf].netrw_curdir = "/x"
    vim.w.netrw_liststyle = 3
    vim.w.netrw_bannercnt = 2
    for lnum, want in pairs({ [2] = "/x/my link", [3] = "/x/run me", [4] = "/x/deeper one" }) do
      vim.api.nvim_win_set_cursor(0, { lnum, 0 })
      eq(explorer.current_path(buf), want, "decorated entry " .. lnum)
    end
    vim.api.nvim_win_set_cursor(0, { 1, 2 })
    eq(
      explorer.current_path(buf),
      "/x/banner",
      "on the banner the word under the cursor, as before"
    )
    -- only the tree style indents with bars: elsewhere they are part of the name
    vim.w.netrw_liststyle = 0
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    eq(explorer.current_path(buf), "/x/│ deeper one", "thin style: a name starting with a bar")
    vim.w.netrw_liststyle, vim.w.netrw_bannercnt = nil, nil
    vim.cmd("enew")
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  vim.o.columns = columns
  for key, value in pairs(saved) do
    vim.g[key] = value[1]
  end
  vim.fn.delete(dir, "rf")
  if not done then
    error(err, 0)
  end
end
