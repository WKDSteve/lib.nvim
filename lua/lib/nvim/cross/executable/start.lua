---@module 'lib.nvim.cross.executable.start'
---`vim.system` and `jobstart` for an argv of `cross.executable`: what they raise for a program that is not there
---names the program, not the unreachable path put before it. Its own module, like `executable.plain`.

local plain = require("lib.nvim.cross.executable.plain")

local M = {}

---@param argv string[]
---@param opts? vim.SystemOpts
---@param on_exit? fun(out: vim.SystemCompleted)
---@return vim.SystemObj
function M.system(argv, opts, on_exit)
  local ok, res = pcall(vim.system, argv, opts, on_exit)
  if not ok then
    error(plain(res), 0)
  end
  return res
end

---@param argv string[]
---@param opts? table
---@return integer job
function M.jobstart(argv, opts)
  local ok, res = pcall(vim.fn.jobstart, argv, opts or vim.empty_dict())
  if not ok then
    error(plain(res), 0)
  end
  return res
end

return M
