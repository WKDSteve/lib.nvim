-- TESTS/normal_buffer_edit_spec.lua -- buf_win_tab.normal_buffer.edit_in_window opens the file the
-- path names, absolute or relative: `$NAME` in it is no variable, a leading "+" is no option of
-- `:edit`, only "~/" is the home folder, and a folder keeps its name.

return function(H)
  local eq = H.eq
  local normal_buffer = require("lib.nvim.buf_win_tab.normal_buffer")

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/local", "p")
  vim.fn.mkdir(dir .. "/home", "p")
  dir = assert(vim.uv.fs_realpath(dir)):gsub("\\", "/")

  -- every file holds its own name, so a wrong one is told apart from a right one
  local names = {
    "$LIB_EDIT_SPEC.md",
    "val.md",
    "~$LIB_EDIT_SPEC.md",
    "+lib_name.md",
    "++lib_name.md",
    "a b.md",
    "#.md",
    "%.md",
    "x[1].md",
    "{y}.md",
    "local/rel.md",
    "home/at_home.md",
  }
  for _, name in ipairs(names) do
    vim.fn.writefile({ name }, dir .. "/" .. name)
  end

  local cwd = vim.uv.cwd()
  local origin = vim.api.nvim_get_current_win()
  vim.cmd("new")
  local target = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(origin)

  -- drops the buffers of the files above and keeps the target window open
  local function wipe()
    vim.api.nvim_win_call(target, function()
      vim.cmd("enew!")
    end)
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(buf):gsub("\\", "/"):find(dir, 1, true) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
  end

  vim.env.LIB_EDIT_SPEC = "val"
  vim.uv.chdir(dir)
  local passed, err = pcall(function()
    ---@param path string
    ---@param name string the file that has to be in the window afterwards
    local function opens(path, name)
      local ok, why = normal_buffer.edit_in_window(target, path)
      eq(why, nil, "no error for " .. path)
      eq(ok, true, "ok for " .. path)
      local buf = vim.api.nvim_win_get_buf(target)
      eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1], name, "the file behind " .. path)
      eq(vim.api.nvim_get_current_win(), origin, "focus stays for " .. path)
    end

    for _, name in ipairs(names) do
      opens(dir .. "/" .. name, name)
    end
    wipe()
    -- relative: the same file, whatever its first character is
    for _, name in ipairs(names) do
      opens(name, name)
    end

    ---@param path string
    ---@return string name of the buffer that `path` opens
    local function buffer_of(path)
      local ok, why = normal_buffer.edit_in_window(target, path)
      eq(why, nil, "no error for " .. path)
      eq(ok, true, "ok for " .. path)
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(target))
      return (name:gsub("\\", "/"))
    end
    -- a file that does not exist yet, in a folder that does not either
    eq(buffer_of("+no_dir/new.md"), dir .. "/+no_dir/new.md", "a new file, under its own name")
    -- outside Windows Neovim itself ends the name of a folder with "/"
    -- where the default plugins are loaded (run_all_tests.sh starts with --clean), netrw takes a folder over on BufEnter
    -- and gives its buffer no name; the name that `:edit` got is what counts here
    local ignored = vim.o.eventignore
    vim.o.eventignore = "BufEnter"
    local named, folder = pcall(buffer_of, "local")
    vim.o.eventignore = ignored
    eq(named, true, "the folder opens: " .. tostring(folder))
    eq((folder:gsub("/$", "")), dir .. "/local", "a folder, under its own name")

    H.with_patched(vim.uv, "os_homedir", function()
      return dir .. "/home"
    end, function()
      opens("~/at_home.md", "home/at_home.md")
    end)
  end)

  vim.env.LIB_EDIT_SPEC = nil
  wipe()
  vim.api.nvim_win_close(target, true)
  vim.uv.chdir(cwd)
  vim.fn.delete(dir, "rf")
  if not passed then
    error(err, 0)
  end
end
