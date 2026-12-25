---@module 'lib.nvim.fs.entry_key'
--- The key of a directory entry: its folder with every link resolved, its own name as it is.
---
--- Two names of one entry have one key. That is what a comparison with a buffer name needs: Linux and
--- macOS resolve the folder of a buffer name, Windows keeps the link the file was opened through.
--- `lib.nvim.fs.normkey` resolves the entry as well, so a file that is itself a link gets the key of
--- the file it leads to -- wrong wherever the entry is renamed, deleted, listed or marked.
---
--- Only an absolute path of this computer has such a key. Every other name comes back unchanged, and
--- nothing is looked at for it: a path on another computer (a look would connect to it), a name with a
--- scheme ("oil://..."), a relative name.

local drive_upper = require("lib.nvim.cross.fs.separators.drive_upper")
local is_windows = require("lib.nvim.cross.platform.is_windows")
local normkey = require("lib.nvim.fs.normkey")

---@param path string  a buffer name, or any other name that is on disk or could be
---@param folders? table<string, string>  the caller's memo: each folder is looked up once for as long as
---  the caller keeps the table. A link that is pointed elsewhere meanwhile is not noticed.
---@return string key  # with forward slashes; `path` itself when it is no absolute path of this computer
return function(path, folders)
  if type(path) ~= "string" then
    return ""
  end
  if path:find("^[/\\][/\\]") then
    return path
  end
  -- elsewhere a backslash is part of a name, except in a path that is one of Windows anyway
  local name = path
  if path:find("^%a:[/\\]") or is_windows() then
    name = path:gsub("\\", "/")
  end
  -- two letters at least before the colon are a scheme, one is a drive
  local root = name:match("^%a:/") or name:match("^/")
  if not root then
    return path
  end
  if #name > #root then
    name = name:gsub("/+$", "")
  end
  if #name <= #root then
    return drive_upper(root)
  end
  local folder, entry = name:match("^(.*/)([^/]*)$")
  -- `normkey` reads a backslash as a separator: that would be another folder
  if folder:find("\\", 1, true) then
    return path
  end
  -- these two name no entry, they name a folder
  if entry == "." or entry == ".." then
    folder, entry = name, nil
  end
  local real = folders and folders[folder]
  if not real then
    real = normkey(folder):gsub("/+$", "")
    if folders then
      folders[folder] = real
    end
  end
  if entry then
    return real .. "/" .. entry
  end
  return real:find("/", 1, true) and real or real .. "/"
end
