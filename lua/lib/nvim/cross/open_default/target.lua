---@module 'lib.nvim.cross.open_default.target'
--- What the text a caller wants opened or shown stands for: an address, or a path, and which one.
---
--- One place for `cross.open_default`, `cross.reveal_in_fm` and `fs.open.url.system_opener`, so that all of
--- them hand over the same name: the value of a variable is never sent to another computer nor put into the
--- name of an existing file, and a name with a dash in front is no option of a program.

local M = {}

---Any URI scheme (`ssh:`, `mailto:`, `file:`, `magnet:`); at least two characters, so a
---drive letter (`C:\x`) stays a path.
---@param text string
---@return boolean
function M.is_url(text)
  return text:match("^%a[%w+.-]+:") ~= nil or text:match("^www%.") ~= nil
end

--- Whether a target that `is_url` leaves to the paths names another computer all the same: a
--- share, or an address with something in front of it (`<https://…`). `//x/y` is a share on Windows and
--- an ordinary path elsewhere.
---@internal
---@param target string
---@param on_windows boolean
---@return boolean
local function names_a_host(target, on_windows)
  -- two characters at least, as in `is_url`: `C://x` is a path
  return target:find("%a[%w+.-]+://") ~= nil
    or target:find(on_windows and "^[/\\][/\\]" or "^\\\\") ~= nil
end

--- The path `target` names. A file that exists under exactly this name keeps it: `$` and `%` are
--- ordinary characters in a file name (`notes/$HOME.md`), so only a leading `~` is resolved for it.
--- Anything else gets its variables expanded (`$HOME/notes.md`), except behind the name of another
--- computer: there the value of a variable would be sent to it.
---@param target string  No URL
---@param on_windows boolean
---@param expand? fun(path: string): string  Default: `lib.nvim.cross.fs.expand_path`
---@return string
function M.path(target, on_windows, expand)
  local uv = vim.uv or vim.loop
  local named = target
  if target == "~" or target:match(vim.fn.has("win32") == 1 and "^~[/\\]" or "^~/") then
    named = (uv.os_homedir() or "~") .. target:sub(2)
  end
  if names_a_host(target, on_windows) or uv.fs_lstat(named) then
    return named
  end
  return (expand or require("lib.nvim.cross.fs.expand_path"))(target)
end

---`path` as an argument of a program: one that starts with a dash gets "./" in front, or the program
---would read it as one of its options.
---@param path string
---@return string
function M.operand(path)
  return path:sub(1, 1) == "-" and "./" .. path or path
end

return M
