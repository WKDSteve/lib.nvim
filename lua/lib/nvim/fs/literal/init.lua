---@module 'lib.nvim.fs.literal'
--- Paths that name what is on disk: a buffer name, a directory entry, the cwd, the output of git or
--- rg. `$NAME` is an ordinary part of such a name ("$HOME.md"), but `vim.fs.normalize` replaces it
--- with the variable's value, and `fnamemodify(":p")` does so in a path that begins with "~".
---
--- What a user typed goes through `lib.nvim.cross.fs.expand_path` instead, once, and is a real name
--- from then on.

local uv = vim.uv or vim.loop

-- read once: `vim.fn` is not callable from every callback, `home` is
local HOME = vim.fn.has("win32") == 1 and "^~[/\\]" or "^~/"

local M = {}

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
