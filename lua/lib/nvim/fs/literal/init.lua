---@module 'lib.nvim.fs.literal'
--- Paths that name what is on disk: a buffer name, a directory entry, the cwd, the output of git or
--- rg. `$NAME` is an ordinary part of such a name ("$HOME.md"), but `vim.fs.normalize` replaces it
--- with the variable's value, and `fnamemodify(":p")` does so in a path that begins with "~".
---
--- What a user typed goes through `lib.nvim.cross.fs.expand_path` instead, once, and is a real name
--- from then on.

require("lib.nvim.fs.literal.@types")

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

---The next entry of a `fs_scandir` handle of `dir`, as `vim.fs.dir` reads it: a file system that names no
---kind is asked with `fs_lstat` (the link itself, not its target).
---@param handle uv.uv_fs_t
---@param dir string
---@return string|nil name
---@return string|nil kind
local function next_entry(handle, dir)
  local name, kind = uv.fs_scandir_next(handle)
  if not name then
    return
  end
  if kind == nil then
    local stat = uv.fs_lstat(M.keep_unc(vim.fs.joinpath(dir, name), dir))
    kind = stat and stat.type or "unknown"
  end
  return name, kind
end

---`vim.fs.dir` for a real name: the same arguments and the same iterator, but `$NAME` and `~` in `path`
---are ordinary characters, on every level. `path` is read through `normalize`.
---
---Yields `name, type`; below the first level `name` is relative to `path` ("sub/file"). A folder that
---cannot be listed yields nothing. `follow` walks linked folders too and, like `vim.fs.dir`, has no
---guard against a link to an ancestor: `depth` is the only bound.
---@param path string
---@param opts? Lib.Fs.Literal.DirOpts
---@return fun(): string?, string? iterator
function M.dir(path, opts)
  opts = opts or {}

  vim.validate("path", path, "string")
  vim.validate("depth", opts.depth, "number", true)
  vim.validate("skip", opts.skip, "function", true)
  vim.validate("follow", opts.follow, "boolean", true)

  path = M.normalize(path)
  if not opts.depth or opts.depth == 1 then
    local handle = uv.fs_scandir(path)
    return function()
      if not handle then
        return
      end
      return next_entry(handle, path)
    end
  end

  -- `path` joined with a relative name; a UNC root keeps both of its slashes
  local function below(name)
    return M.keep_unc(vim.fs.joinpath(path, name), path)
  end

  return coroutine.wrap(function()
    local queue, head = { { path, 1 } }, 1
    while queue[head] do
      local relative, level = queue[head][1], queue[head][2]
      queue[head] = false
      head = head + 1
      local folder = level == 1 and relative or below(relative)
      local handle = uv.fs_scandir(folder)
      while handle do
        local name, kind = next_entry(handle, folder)
        if not name then
          break
        end
        local entry = level == 1 and name or vim.fs.joinpath(relative, name)
        coroutine.yield(entry, kind)
        if
          opts.depth
          and level < opts.depth
          and (kind == "directory" or (kind == "link" and opts.follow and (
            uv.fs_stat(below(entry)) or {}
          ).type == "directory"))
          and (not opts.skip or opts.skip(entry) ~= false)
        then
          queue[#queue + 1] = { entry, level + 1 }
        end
      end
    end
  end)
end

return M
