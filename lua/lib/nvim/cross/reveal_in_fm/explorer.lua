---@module 'lib.nvim.cross.reveal_in_fm.explorer'
--- Windows: select a file in Explorer with `explorer.exe` itself, without the PowerShell helper.
---
--- Explorer reads its command line by its own rules. It wants the quotes around the path only,
--- `/select,"C:\a, b\c.txt"`: without them it splits the path at a comma and opens another folder.
--- An argv list cannot say that. libuv quotes an argument as a whole and writes a quote inside it
--- as `\"`. So the command line is built here and handed over as it is (`verbatim`).

local uv = vim.uv or vim.loop

local M = {}

---The arguments behind `explorer.exe`, for a spawn that quotes nothing.
---@param path string  Absolute Windows path; `/` becomes `\`
---@return string[]|nil args  # one element
---@return string|nil err  # a path no Windows name can have
function M.select_args(path)
  if path:find('[%c"]') then
    return nil, "the path contains a double quote or a control character"
  end
  return { '/select,"' .. path:gsub("/", "\\") .. '"' }
end

---Open the folder of `path` with the file selected. Native Windows only: WSL builds the command
---line of a Windows program itself.
---@param path string  Absolute Windows path
---@return boolean ok
---@return string|nil err
function M.select(path)
  local args, why = M.select_args(path)
  if not args then
    return false, why
  end
  local handle, err
  handle, err = uv.spawn("explorer.exe", {
    args = args,
    verbatim = true,
    detached = true,
  }, function()
    if handle and not handle:is_closing() then
      handle:close()
    end
  end)
  if not handle then
    return false, "explorer.exe did not start: " .. tostring(err)
  end
  -- Explorer may outlive Neovim
  handle:unref()
  return true, nil
end

return M
