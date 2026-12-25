---@module 'lib.nvim.cross.machine_role'
--- The one place that reads `NVIM_MACHINE_ROLE`.
---
--- The value is read as the nvim config's `machine.lua` reads it: any case, and blanks around it are
--- ignored (cmd's `set NVIM_MACHINE_ROLE=workstation ` keeps the blank). It is read on every call,
--- through libuv: `vim.env` is a Vimscript round trip and raises E5560 in a fast event.

require("lib.nvim.cross.machine_role.@types")

local uv = vim.uv or vim.loop

---@type Lib.Cross.MachineRole
local M = {}

function M.get()
  return vim.trim(uv.os_getenv("NVIM_MACHINE_ROLE") or ""):lower()
end

function M.is_workstation()
  return M.get() == "workstation"
end

return M
