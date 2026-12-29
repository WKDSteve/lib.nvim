-- TESTS/lock_script_path_spec.lua — lock.ps1 is found after a `cd`, also when lib was loaded over a
-- relative path.

return function(H)
  if vim.fn.has("win32") ~= 1 then
    print("n/a  the holder lookup is for Windows")
    return
  end
  local name = "lib.nvim.cross.fs.lock"
  local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
  local before, real_loaded, real_system = vim.fn.getcwd(), package.loaded[name], vim.system
  local elsewhere = vim.fn.tempname()
  vim.fn.mkdir(elsewhere, "p")

  local argv
  local ok, err = pcall(function()
    vim.api.nvim_set_current_dir(root)
    -- as `require` does over a relative runtime path: the source of the chunk is relative
    local lock = assert(loadfile("lua/lib/nvim/cross/fs/lock/init.lua"))()
    vim.api.nvim_set_current_dir(elsewhere)
    vim.system = function(cmd)
      argv = cmd
      return { wait = function() end, kill = function() end }
    end
    lock.who(elsewhere .. "\\nothing.txt", function() end)
    local file = io.open(elsewhere .. "\\held.txt", "w")
    assert(file):close()
    lock.who(elsewhere .. "\\held.txt", function() end)
  end)
  vim.system, package.loaded[name] = real_system, real_loaded
  vim.api.nvim_set_current_dir(before)
  vim.fn.delete(elsewhere, "rf")
  H.ok(ok, tostring(err))

  local script
  for i, part in ipairs(argv or {}) do
    if part == "-File" then
      script = argv[i + 1]
    end
  end
  H.ok(script ~= nil, "the helper script was handed to PowerShell")
  H.ok((vim.uv or vim.loop).fs_stat(script) ~= nil, "and it is found from where Neovim stands now")
end
