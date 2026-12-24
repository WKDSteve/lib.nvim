---@module 'lib.nvim.fs.glob_escape'
--- A directory path as a glob pattern that matches exactly that directory.
---
--- `lib.nvim.fs.globbable` plus the other characters of a folder name that
--- `vim.fn.glob`/`globpath` read as pattern syntax: `[ ] * ? { }`, the `,`
--- that separates the directories of `globpath`, `$` and `` ` `` (expanded),
--- and the backslash. Outside Windows each gets a backslash in front. So does
--- a `%`, `#` or `<` at the start, which stands for the current or alternate
--- file there; `%NAME%` is no variable for glob, on Windows neither.
---
--- The answer is a *pattern*, for glob only: it is not a path any more, and
--- `uv.fs_*` or `readdir` find nothing under it. `globbable` stays the one to
--- use where the result also serves as a path.
---
--- On Windows the backslash is the separator, so an escaped form would name
--- another folder. There `[`, `$` and `` ` `` are written as a class of one
--- character (`[[]`, `[$]`), which Neovim matches and does not expand. `{`, `}`
--- and `,` have no such spelling; the README says where that matters. Take
--- `lib.nvim.fs.collect_recursive` where any name must work.

local globbable = require("lib.nvim.fs.globbable")
local is_windows = require("lib.nvim.cross.platform.is_windows")

---@param root string|nil  directory path, taken literally
---@return string pattern  to put in front of a glob, or to hand to globpath
return function(root)
  local path = globbable(root)
  if is_windows() then
    return (path:gsub("[%[$`]", "[%0]"):gsub("^[%%#<]", "[%0]"))
  end
  return (path:gsub("[\\%[%]*?{},$`]", "\\%0"):gsub("^[%%#<]", "\\%0"))
end
