---@module 'lib.nvim.cross.fs.to_absolute'
--- Resolve any path spec -- relative, `~`/env-prefixed, mixed-separator, or
--- made up of nothing but separator characters -- to its absolute,
--- trailing-separator-free, forward-slash form. Composes the pure
--- `cross.fs` helpers around `vim.fn.fnamemodify(path, ":p")`, the one step
--- here that actually touches the filesystem/cwd.
---
--- `separators.collapse_dots` runs on the input *before* `fnamemodify`, not
--- just on its output: a path made up entirely of separators ("//",
--- "\\\\", "\\/\\", any length or mix) collapses there to a single POSIX
--- "/", which `fnamemodify` then resolves to the current drive's root on
--- Windows and to the real filesystem root on POSIX -- both correctly.
--- Skipping that pre-pass and handing such a path to `fnamemodify` as-is
--- does not: a naive trailing-separator strip collapses it to "", which
--- resolves to the cwd instead of the root, and on POSIX a literal `\` is
--- just an ordinary filename character, so an un-collapsed backslash-heavy
--- input resolves relative to the cwd rather than to anything the caller
--- meant. `collapse_dots` runs a second time on `fnamemodify`'s own output
--- because that modifier both expects the native separator on its input on
--- some platforms and re-adds a trailing separator to what it returns.
---
--- The root of a drive keeps its slash on Windows, `C:/`: `C:` alone is the
--- current folder of that drive, for the system as for `fnamemodify`. So `C:`
--- in the input means that folder, too.
---
--- What stands for a folder ("~", a variable) is filled in before the segments
--- are collapsed: "~/.." is the parent of the home folder, not nothing at all.

local expand_path = require("lib.nvim.cross.fs.expand_path")
local literal = require("lib.nvim.fs.literal")
local collapse_dots = require("lib.nvim.cross.fs.separators.collapse_dots")
local unify_slashes = require("lib.nvim.cross.fs.separators.unify_slashes")
local is_windows = require("lib.nvim.cross.platform.is_windows")

---`collapse_dots`, but the root of a drive (`C:/`, `//?/C:/`) keeps its slash on Windows.
---@param path string
---@return string
local function collapse(path)
  local out = collapse_dots(path)
  if (out:find("^%a:$") or out:find("^//[?.]/%a:$")) and path:find("%a:[/\\]") and is_windows() then
    return out .. "/"
  end
  return out
end

---@param path string
---@param opts? { literal?: boolean }  `literal`: `path` is a real name, only a leading "~/" is resolved
---@return string
return function(path, opts)
  assert(
    type(path) == "string",
    "[lib.nvim.cross.fs.to_absolute] parameter 'path' must be type of string, but is " .. type(path)
  )
  -- a table, not just truthy: `f(s:gsub(...))` passes the count here
  local is_literal = type(opts) == "table" and opts.literal
  local spelled = unify_slashes(path)
  -- `home` once more behind the variables: the value of one may begin with "~/"
  local unified = collapse(literal.home(is_literal and spelled or expand_path(spelled)))
  if unified == "" then
    -- ".", "a/..", "": the cwd. Nothing but separators is "/" already.
    unified = "."
  elseif unified == "~" or unified:sub(1, 2) == "~/" then
    -- "./~/x": a folder of that name; the home folder has been filled in above
    unified = "./" .. unified
  end
  if is_literal then
    return collapse(literal.absolute(unified))
  end
  return collapse(vim.fn.fnamemodify(unified, ":p"))
end
