-- TESTS/sheets/minit.lua -- the init of the child editor of the test sheets (not of the specs: those run in
-- TESTS/run.lua). This checkout is on the runtimepath, and `_G.sheet_plugins(...)` looks for the plugins a sheet shows
-- together with lib.nvim: they depend on lib.nvim, not the other way round, so where one is missing the sheet is a
-- skip with a reason.

vim.opt.rtp:prepend(vim.fn.getcwd())
vim.o.swapfile = false
vim.opt.shortmess:append("I")

local root = vim.fs.normalize(vim.fn.getcwd())

---The folder of plugin `name`: .deps/<name>, or beside this checkout. (No $<NAME>_DIR: the child does not get it.)
---@param name string
---@return string|nil
local function find(name)
  for _, dir in ipairs({ root .. "/.deps/" .. name, vim.fs.dirname(root) .. "/" .. name }) do
    if vim.fn.isdirectory(dir .. "/lua") == 1 then
      return dir
    end
  end
  return nil
end

---Put the plugins on the runtimepath, behind lib.nvim. False when one is missing.
---@param ... string
---@return boolean
function _G.sheet_plugins(...)
  local dirs = {}
  for i, name in ipairs({ ... }) do
    local dir = find(name)
    if not dir then
      return false
    end
    dirs[i] = dir
  end
  for _, dir in ipairs(dirs) do
    vim.opt.rtp:append(dir)
  end
  return true
end
