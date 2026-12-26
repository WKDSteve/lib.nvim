---@module 'lib.nvim.fs.literal'
--- Paths that name what is on disk: a buffer name, a directory entry, the cwd, the output of git or
--- rg. `$NAME` is an ordinary part of such a name ("$HOME.md"), but `vim.fs.normalize` replaces it
--- with the variable's value, and `fnamemodify(":p")` does so in a path that begins with "~".
---
--- What a user typed goes through `lib.nvim.cross.fs.expand_path` instead, once, and is a real name
--- from then on.

local uv = vim.uv or vim.loop

-- read once: `vim.fn` is not callable from every callback, `home` is
local WINDOWS = vim.fn.has("win32") == 1
local HOME = WINDOWS and "^~[/\\]" or "^~/"

local M = {}

---`joined`, what `vim.fs.joinpath` made of parts that begin with `first`, with both leading slashes of a UNC path:
---joinpath makes one of the two, which names another place. Nothing is added where two are left.
---@param joined string
---@param first string|nil
---@param windows? boolean Default: the system Neovim runs on.
---@return string
function M.keep_unc(joined, first, windows)
  if windows == nil then
    windows = WINDOWS
  end
  local unc = type(first) == "string" and first:find(windows and "^[/\\][/\\][^/\\]" or "^//[^/]")
  if unc and joined:find("^[/\\]") and not joined:find("^[/\\][/\\]") then
    return "/" .. joined
  end
  return joined
end

---`path` with a leading "~" resolved where it stands for the home folder: alone or before a
---separator. "~$doc.docx" and "~other/x" are names.
---@param path string
---@return string
function M.home(path)
  if path == "~" or path:match(HOME) then
    return (uv.os_homedir() or "~") .. path:sub(2)
  end
  return path
end

---`vim.fs.normalize` for a real name: separators and dot segments only, nothing is expanded.
---@param name string
---@return string
function M.normalize(name)
  -- `vim.fs.normalize` reads any leading "~" as the home folder; a "./" goes away again
  if name:sub(1, 1) == "~" then
    name = "./" .. name
  end
  return vim.fs.normalize(name, { expand_env = false })
end

---`fnamemodify(path, ":p")` that expands nothing but a leading "~/". Not normalized.
---@param path string
---@return string
function M.absolute(path)
  path = M.home(path)
  if path:sub(1, 1) == "~" then
    path = "./" .. path
  end
  return vim.fn.fnamemodify(path, ":p")
end

return M
