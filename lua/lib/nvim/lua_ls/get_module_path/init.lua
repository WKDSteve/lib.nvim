---@module 'lib.nvim.lua_ls.get_module_path'

---Whether `dir` is where modules start: a repository, or a folder on the 'runtimepath'.
---@param dir string
---@return boolean
local function is_root(dir)
  if vim.uv.fs_stat(dir .. "/.git") then
    return true
  end
  for _, entry in ipairs(vim.api.nvim_list_runtime_paths()) do
    if require("lib.nvim.fs.literal").normalize(entry) == dir then
      return true
    end
  end
  return false
end

---Convert file path to Lua module path. With several `/lua/` in the path (`~/lua/proj/lua/x.lua`, or this plugin's
---own `lua/lib/lua/strings/`) the one directly below a repository or a 'runtimepath' folder counts, else the first.
---@param filepath string Absolute path to file
---@return string|nil module_path
return function(filepath)
  local normalized = filepath:gsub("\\", "/")
  local lua_idx = normalized:find("/lua/", 1, true)
  if not lua_idx then
    return nil
  end
  local idx = normalized:find("/lua/", lua_idx + 1, true) and lua_idx or nil
  while idx do
    if is_root(normalized:sub(1, idx - 1)) then
      lua_idx = idx
      break
    end
    idx = normalized:find("/lua/", idx + 1, true)
  end

  local after_lua = normalized:sub(lua_idx + 5)
  local without_ext = after_lua:gsub("%.lua$", "")
  without_ext = without_ext:gsub("/init$", "")
  local module_path = without_ext:gsub("/", ".")

  return module_path
end
