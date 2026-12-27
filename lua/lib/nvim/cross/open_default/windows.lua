---@module 'lib.nvim.cross.open_default.windows'
--- The program that opens a target on Windows (and from WSL), and its argv.
---
--- `opener` is the one place that decides it: a URL goes to
--- `rundll32.exe url.dll,FileProtocolHandler` on every machine, a file or folder too, except on the
--- machine whose role (`lib.nvim.cross.machine_role`) is "workstation": there it goes to `explorer.exe`.

local machine_role = require("lib.nvim.cross.machine_role")
-- a bare program name is never started from the current folder
local executable = require("lib.nvim.cross.executable")

local uv = vim.uv or vim.loop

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
  if is_path and machine_role.is_workstation() then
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

---The path as explorer.exe has to read it on its command line. It wants quotes around every path: without them
---`C:\a,b` ends at the comma and Documents opens (measured). Only a drive root goes without: in `"C:\"` the
---separator would stand before the closing quote, which the usual rules read as a quote inside the argument, and
---there is nothing in `C:\` that needs quotes. Measured 2026-12-24: a folder `a,b`, `C:\`, a folder called `%TEMP%` and
---a share with a comma in the path all open.
---@param path string
---@return string
function M.explorer_argument(path)
  local drive = path:match("^(%a:)[/\\]+$")
  return drive and drive .. "\\" or '"' .. path:gsub("[/\\]+$", "") .. '"'
end

---The argv that opens `target`, or why it is not opened. The target is one argument.
---@param target string  A URL, or an absolute backslashed path
---@param is_path boolean
---@param wsl boolean
---@return string[]|nil argv
---@return string|nil err
---@return boolean|nil verbatim  The arguments carry their own quotes: for `M.start`, not for a spawn that adds some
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
    local exe = program(name, wsl)
    if wsl then
      -- WSL writes the command line itself and quotes only an argument with a blank: explorer.exe would cut
      -- a path at its comma
      if not target:find(",", 1, true) then
        return { exe, target }
      end
    elseif not exe:find("%s") then
      return { exe, M.explorer_argument(target) }, nil, true
    end
    -- else: nothing quotes the name of the program in a verbatim command line
    name = "rundll32"
  end
  if not is_path then
    -- rundll32 reads the rest of its command line as the address, where a quote does not survive
    target = target:gsub('"', "%%22")
  end
  -- Only the comma behind `url.dll` separates. Measured 2026-12-24: folders `a,b` and `a&b,c%20d` open.
  return { program(name, wsl), "url.dll,FileProtocolHandler", target }
end

---Start an argv whose arguments carry their own quotes. libuv would quote an argument as a whole, only when it has a
---blank, and write a quote inside it as `\"`. The program goes on when Neovim ends.
---@param argv string[]
---@param on_exit? fun(code: integer)  Called on the main loop
---@return boolean ok
---@return string|nil err
function M.start(argv, on_exit)
  local handle, err
  handle, err = uv.spawn(executable.argv0(argv[1], { uv = true }), {
    args = vim.list_slice(argv, 2),
    verbatim = true,
    detached = true,
  }, function(code)
    if handle and not handle:is_closing() then
      handle:close()
    end
    if on_exit then
      vim.schedule(function()
        on_exit(code)
      end)
    end
  end)
  if not handle then
    return false, argv[1] .. " did not start: " .. tostring(err)
  end
  handle:unref()
  return true, nil
end

return M
