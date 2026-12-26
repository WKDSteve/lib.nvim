---@module 'lib.nvim.fs.moved_buffers'
--- The open buffers of a file or folder that is renamed or moved: which ones there are, and their new names.
---
--- A buffer can have another name for the same file: Windows keeps the link it was opened through,
--- elsewhere Neovim resolves the folder. A buffer that is missed keeps the old name, and its next
--- `:w` writes the old file again.
---
--- Nothing here touches the disk or says anything: the caller renames between `plan` and `follow`, in
--- its own way (`git mv`, with or without overwriting), and has its own message for what is left.

local case_blind = require("lib.nvim.cross.platform.case_blind")
local entry_key = require("lib.nvim.fs.entry_key")
local foreign_host = require("lib.nvim.fs.foreign_host")
local is_windows = require("lib.nvim.cross.platform.is_windows")
local literal = require("lib.nvim.fs.literal")
local same_path = require("lib.nvim.fs.same_path")

local uv = vim.uv or vim.loop

local M = {}

---@param path string
---@return string
local function absolute(path)
  path = literal.absolute(path)
  if is_windows() then
    path = path:gsub("\\", "/")
  end
  return (path:gsub("(.)[/\\]+$", "%1"))
end

---How many entries of `folder` have the letters of `name`, in whatever case. 0 when it cannot be listed.
---@param folder string
---@param name string
---@return integer
local function entries_named(folder, name)
  local lower, upper = vim.fn.tolower(name), vim.fn.toupper(name)
  local entries, found = uv.fs_scandir(folder), 0
  while entries do
    local entry = uv.fs_scandir_next(entries)
    if not entry then
      break
    end
    if vim.fn.tolower(entry) == lower or vim.fn.toupper(entry) == upper then
      found = found + 1
    end
  end
  return found
end

---Does the folder of `entry` ignore upper and lower case? Asked with the entry itself: is it there under its name with
---the case of every letter turned round? The platform does not tell: macOS has volumes that know the case, Linux mounts
---some that do not. Only looks, and only on this computer.
---@param entry string  as `entry_key` answers it
---@return boolean|nil  nil when that does not become clear
local function folder_ignores_case(entry)
  if foreign_host(entry) or not (entry:find("^/") or entry:find("^%a:/")) then
    return nil
  end
  local folder, name = entry:match("^(.*/)([^/]+)$")
  if not folder then
    return nil
  end
  local turned = name:gsub("%a", function(letter)
    local upper = letter:upper()
    return upper == letter and letter:lower() or upper
  end)
  local there = turned ~= name and uv.fs_lstat(entry)
  if not there then
    return nil
  end
  local other, _, code = uv.fs_lstat(folder .. turned)
  if not other then
    if code == "ENOENT" then
      return false
    end
    return nil
  end
  if (there.ino or 0) == 0 then
    return nil
  end
  if other.ino ~= there.ino or other.dev ~= there.dev then
    return false
  end
  -- One number under both names: one entry, two hard links, or two files whose numbers look alike (Windows' are often
  -- rounded). The folder tells: with two entries of that name it knows the case.
  local found = entries_named(folder, turned)
  if found > 0 then
    return found == 1
  end
  return nil -- it cannot be listed
end

---Are `a` and `b`, one path but for upper and lower case, one folder? Every part that differs has to be one entry
---under both spellings. The file number does not tell: it is often rounded on Windows drives (also seen from WSL).
---@param a string  with forward slashes
---@param b string  with forward slashes
---@return boolean
local function one_folder(a, b)
  if not uv.fs_stat(a) or not uv.fs_stat(b) then
    return false
  end
  local left, right = vim.split(a, "/", { plain = true }), vim.split(b, "/", { plain = true })
  if #left ~= #right then
    return false
  end
  local is_respelling = require("lib.nvim.cross.fs.mutate").is_respelling
  -- `//server/share`: parts 3 and 4
  local unc = is_windows() and a:find("^//[^/]") ~= nil and b:find("^//[^/]") ~= nil
  for i, name in ipairs(left) do
    local other = right[i]
    -- a drive letter, a server and a share have nothing above them that could be listed
    local rootish = (i == 1 and name:find("^%a:$") ~= nil) or (unc and (i == 3 or i == 4))
    if name ~= other and not rootish then
      local above = table.concat(left, "/", 1, i - 1) .. "/"
      if not is_respelling(above .. name, above .. other) then
        return false
      end
    end
  end
  return true
end

M._one_folder = one_folder -- for the spec

---The memo of `entry_key` for the plans of one run, when the caller keeps none.
---@type table<string, string>|nil
local run_folders

---A run is what happens before the event loop gets its next turn: a batch that renames many entries one after
---another. Whatever is pointed elsewhere by other hands comes after that, so the memo is dropped there.
---@return table<string, string>
local function folders_of_run()
  if not run_folders then
    run_folders = {}
    vim.schedule(function()
      run_folders = nil
    end)
  end
  return run_folders
end

---Can the rename of `from` to `to` change where a folder leads? Only that of one file to a free name, or over another
---file, cannot: a folder, a link and whatever cannot be looked at can. Never looks on another computer.
---@param from string
---@param to string
---@return boolean
local function moves_folders(from, to)
  if foreign_host(from) or foreign_host(to) or vim.fn.getftype(from) ~= "file" then
    return true
  end
  local there = vim.fn.getftype(to)
  return there ~= "" and there ~= "file"
end

---The buffers of the entry `from`, and of the files below it when it is a folder, each with the name
---it has once `from` is `to`. Call it before the entry is renamed: afterwards nothing can be looked
---up under the old name. The result is a plain list, so a caller that wants fewer filters it.
---
---A buffer keeps the way it was opened: `link/old/a.md` becomes `link/new/a.md`. The entry itself is
---not resolved, so a link that is renamed leaves the buffer of the file it leads to alone.
---
---What the folders of the names lead to is looked up once per run, not once per plan: until the event loop gets its
---next turn, or a plan is for a folder or a link, whose rename changes it.
---
---Whether `A.md` and `a.md` are one file is asked once, in the folder of `from`. When that does not become clear, or the
---folder is on another computer, the rule of the platform counts (`lib.nvim.cross.platform.case_blind`).
---@param from string
---@param to string
---@param folders? table<string, string>  the memo of `lib.nvim.fs.entry_key`, to keep it for longer than one run; it
---  is emptied here when `from` or `to` is a folder or a link
---@return Lib.Fs.MovedBuffer[]
function M.plan(from, to, folders)
  folders = folders or folders_of_run()
  from, to = absolute(from), absolute(to)
  local old, new = entry_key(from, folders), entry_key(to, folders)
  local old_name, new_name = vim.fs.basename(old), vim.fs.basename(new)
  local old_folder = old:sub(1, -#old_name - 1)
  local ignore_case = folder_ignores_case(old)
  if ignore_case == nil then
    ignore_case = case_blind()
  end
  local as_here = { ignore_case = ignore_case }

  ---@param a string
  ---@param b string
  ---@return boolean
  local function same_folder(a, b)
    if not same_path(a, b, as_here) then
      return false
    end
    -- what lies above can know the case nevertheless: two drives, mounted at `Data` and `data`
    return not ignore_case or case_blind() or same_path(a, b) or one_folder(a, b)
  end

  ---@param key string  as `entry_key` answers it
  ---@return boolean
  local function is_old(key)
    if not same_path(key, old, as_here) then
      return false
    end
    local folder = ignore_case and key:match("^.*/")
    return not folder or same_folder(folder, old_folder)
  end

  local stays = same_folder(old_folder, new:sub(1, -#new_name - 1))
  -- a name and the separators around it: elsewhere than on Windows a backslash is part of the name
  local part = is_windows() and "()[^/\\]+()" or "()[^/]+()"

  ---@param name string
  ---@return string|nil
  local function renamed(name)
    -- the entry is a part of the name, whatever leads to it
    for first, after in name:gmatch(part) do
      local this = name:sub(first, after - 1)
      -- every part of every buffer comes by here: `same_path` only where it can tell more
      if
        (this == old_name or ignore_case and same_path(this, old_name, as_here))
        and is_old(entry_key(name:sub(1, after - 1), folders))
      then
        return (stays and name:sub(1, first - 1) .. new_name or to) .. name:sub(after)
      end
    end
    -- opened through a link that leads below the entry: that link will be dead
    local key = entry_key(name, folders)
    if key:find("^[/\\]", #old + 1) and is_old(key:sub(1, #old)) then
      return to .. key:sub(#old + 1)
    end
    return nil
  end

  local plan = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    local moved = name ~= "" and renamed(name)
    if moved then
      plan[#plan + 1] = { buf = buf, name = name, to = moved }
    end
  end
  -- The caller renames next: what is known of the folders may be wrong afterwards.
  if moves_folders(from, to) then
    for folder in pairs(folders) do
      folders[folder] = nil
    end
  end
  return plan
end

---@param buf integer
---@return integer
local function rank(buf)
  if vim.bo[buf].modified then
    return 1
  end
  return vim.api.nvim_buf_is_loaded(buf) and 2 or 3
end

---Read the file again. `:edit` and not `:edit!`: text that an autocommand has changed meanwhile stays.
local function read_again()
  vim.cmd("silent! keepalt edit")
end

---Give the buffers of `plan` their new names, after the entry was renamed. One with unsaved changes
---keeps them, and its next `:w` asks for the `!` (E13). The others are read again, because Vim refuses
---`:w` in a buffer that was not read under its name.
---
---Two buffers can show one file, one opened through a link and one not. Neovim gives the new name to
---one of them only (E95): to the one with unsaved changes, if there is one.
---@param plan Lib.Fs.MovedBuffer[]
---@param settle? fun(buf: integer)  instead of reading again; called in the buffer, only for one that is loaded,
---  has no unsaved changes and shows a file
---@return Lib.Fs.LeftBuffer[] left  the loaded or listed buffers that still have the old name
---@return integer moved  how many have the new one
function M.follow(plan, settle)
  local order = {}
  for i, item in ipairs(plan) do
    if vim.api.nvim_buf_is_valid(item.buf) then
      order[#order + 1] = { item = item, rank = rank(item.buf), i = i }
    end
  end
  table.sort(order, function(a, b)
    if a.rank ~= b.rank then
      return a.rank < b.rank
    end
    return a.i < b.i
  end)

  local left, moved = {}, 0
  for _, entry in ipairs(order) do
    local buf, item = entry.item.buf, entry.item
    -- an autocommand, or the new name of the buffer before, may have taken it away
    if vim.api.nvim_buf_is_valid(buf) then
      local bo = vim.bo[buf]
      local loaded = vim.api.nvim_buf_is_loaded(buf)
      if not pcall(vim.api.nvim_buf_set_name, buf, item.to) then
        if loaded or bo.buflisted then
          left[#left + 1] = {
            buf = buf,
            name = item.name,
            to = item.to,
            modified = bo.modified,
            text = ("buffer %d keeps the old name %s%s: another buffer has %s"):format(
              buf,
              item.name,
              bo.modified and " and its unsaved changes" or "",
              item.to
            ),
          }
        end
      else
        moved = moved + 1
        -- only what is a file: a scratch buffer of a plugin has text that is nowhere else
        if loaded and not bo.modified and bo.buftype == "" then
          pcall(vim.api.nvim_buf_call, buf, function()
            (settle or read_again)(buf)
          end)
        end
      end
    end
  end
  return left, moved
end

return M
