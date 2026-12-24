---@module 'lib.nvim.cross.open_default.windows'
--- The program that opens a target on Windows (and from WSL), and its argv.
---
--- `opener` is the one place that decides it: a URL goes to
--- `rundll32.exe url.dll,FileProtocolHandler` on every machine, a file or folder too, except on the
--- machine whose `NVIM_MACHINE_ROLE` is "workstation": there it goes to `explorer.exe`.

local M = {}

---The program for this kind of target. The role is read on every call.
---@param is_path boolean
---@return "explorer"|"rundll32"
local function opener(is_path)
  -- A URL: ShellExecute in-process: `?`, `&`, `%xx` and long URLs arrive intact and the exit
  -- code is reliable. Not `cmd.exe /C start` (its tokenizer cuts a bare `&`: any link
  -- with 2+ query params) and not `explorer.exe`: that is a folder browser which, given
  -- a URL with `?`, `&` or a `%xx` escape, takes the argument for a path pattern, drops
  -- it and opens the Documents folder instead -- in a hidden window, since children
  -- start hidden -- while exiting 1 exactly as on success. Measured 2026-10-14 against
  -- Chrome: `https://x/plain` opened, `https://x/?q=1` and `https://x/a&b=1` did not.
  if is_path and (vim.env.NVIM_MACHINE_ROLE or ""):lower() == "workstation" then
    return "explorer"
  end
  return "rundll32"
end

--- Below the folder of Windows.
local PROGRAMS = { explorer = "explorer.exe", rundll32 = "System32/rundll32.exe" }

---The full path of a program of Windows, so that the search path does not decide which one starts.
---Its bare name when the folder of Windows is not known.
---@param name "explorer"|"rundll32"
---@param wsl boolean
---@return string
local function program(name, wsl)
  local below = PROGRAMS[name]
  if wsl then
    -- `SystemRoot` does not reach WSL. The search path has the folder as the drive is mounted.
    for dir in (vim.env.PATH or ""):gmatch("[^:]+") do
      local root = dir:match("^(/.*)/[Ss][Yy][Ss][Tt][Ee][Mm]32/?$")
      if root and vim.fn.executable(root .. "/" .. below) == 1 then
        return root .. "/" .. below
      end
    end
  else
    for _, variable in ipairs({ "SystemRoot", "windir" }) do
      local root = vim.env[variable]
      if root and root:match("^%a:[/\\]") then
        return ((root:gsub("[/\\]+$", "") .. "/" .. below):gsub("/", "\\"))
      end
    end
  end
  return below:match("[^/]*$")
end

---The argv that opens `target`, or why it is not opened. The target is one argument.
---@param target string  A URL, or an absolute backslashed path
---@param is_path boolean
---@param wsl boolean
---@return string[]|nil argv
---@return string|nil err
function M.argv(target, is_path, wsl)
  if target:find("%c") then
    return nil, "the target contains a control character"
  end
  if is_path then
    if target:find('"', 1, true) then
      return nil, "the path contains a double quote"
    end
    -- `C:\a b\` would be quoted as `"C:\a b\\"`; a drive root keeps its separator
    target = target:gsub("([^:\\])\\+$", "%1")
  end

  local name = opener(is_path)
  if name == "explorer" then
    return { program(name, wsl), target }
  end
  if not is_path then
    -- rundll32 reads the rest of its command line as the address, where a quote does not survive
    target = target:gsub('"', "%%22")
  end
  return { program(name, wsl), "url.dll,FileProtocolHandler", target }
end

return M
