---@module 'lib.nvim_usrcmds.actions'
---@brief The command bodies, shared by both surfaces.
---@description
--- The flat commands (`:CwdHere`, `:PowershellProfile`) and the `:Lib` verb's
--- routes dispatch to the exact same functions, so the two surfaces cannot
--- drift into doing different things under the same name.

local notify = require("lib.nvim.notify").create("[lib.nvim_usrcmds]")

local M = {}

--- CDX: neo-tree/nvim-tree/netrw do not auto-refresh after `lcd`; a manual
--- CDX: refresh of the active file-tree plugin is still to be implemented here.

---Set the local (window) cwd to the directory of the current buffer.
---@return nil
function M.cwd_here()
  local bufname = vim.api.nvim_buf_get_name(0)
  if bufname == "" then
    return
  end
  local dir = vim.fn.fnamemodify(bufname, ":p:h")
  local ok, err = require("lib.nvim.fs.chdir")(dir, { scope = "win" })
  if not ok then
    notify.error(err or "could not change the directory")
  end
end

---Open the active PowerShell profile (`$PROFILE`) in Neovim.
---@return nil
function M.powershell_profile()
  local executable = require("lib.nvim.cross.executable")
  if not executable.installed("powershell") then
    notify.error("PowershellProfile: powershell not available on this system")
    return
  end
  local res = require("lib.nvim.cross.executable.start")
    .system(
      executable.argv({ "powershell", "-NoProfile", "-Command", "[Console]::Write($PROFILE)" }),
      { text = true }
    )
    :wait()
  local path = res.code == 0 and res.stdout or nil
  if path and path ~= "" then
    require("lib.nvim.buffer.open_literal")(path)
  else
    notify.error("PowershellProfile: could not resolve profile path")
  end
end

---Regenerate helptags for every installed plugin.
---@return nil
function M.helptags()
  vim.cmd("helptags ALL")
end

return M
