---@module 'lib.nvim.fs.moved_buffers'
--- The open buffers of a file or folder that is renamed or moved: which ones there are, and their new names.
---
--- A buffer can have another name for the same file: Windows keeps the link it was opened through,
--- elsewhere Neovim resolves the folder. A buffer that is missed keeps the old name, and its next
--- `:w` writes the old file again.
---
--- Nothing here touches the disk or says anything: the caller renames between `plan` and `follow`, in
--- its own way (`git mv`, with or without overwriting), and has its own message for what is left.

local entry_key = require("lib.nvim.fs.entry_key")
local is_windows = require("lib.nvim.cross.platform.is_windows")
local literal = require("lib.nvim.fs.literal")
local same_path = require("lib.nvim.fs.same_path")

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

---The buffers of the entry `from`, and of the files below it when it is a folder, each with the name
---it has once `from` is `to`. Call it before the entry is renamed: afterwards nothing can be looked
---up under the old name. The result is a plain list, so a caller that wants fewer filters it.
---
---A buffer keeps the way it was opened: `link/old/a.md` becomes `link/new/a.md`. The entry itself is
---not resolved, so a link that is renamed leaves the buffer of the file it leads to alone.
---@param from string
---@param to string
---@param folders? table<string, string>  see `lib.nvim.fs.entry_key`; a new one after a folder was renamed
---@return Lib.Fs.MovedBuffer[]
function M.plan(from, to, folders)
  folders = folders or {}
  from, to = absolute(from), absolute(to)
  local old, new = entry_key(from, folders), entry_key(to, folders)
  local old_name, new_name = vim.fs.basename(old), vim.fs.basename(new)
  local stays = same_path(old:sub(1, -#old_name - 1), new:sub(1, -#new_name - 1))
  -- a name and the separators around it: elsewhere than on Windows a backslash is part of the name
  local part = is_windows() and "()[^/\\]+()" or "()[^/]+()"

  ---@param name string
  ---@return string|nil
  local function renamed(name)
    -- the entry is a part of the name, whatever leads to it
    for first, after in name:gmatch(part) do
      if
        same_path(name:sub(first, after - 1), old_name)
        and same_path(entry_key(name:sub(1, after - 1), folders), old)
      then
        return (stays and name:sub(1, first - 1) .. new_name or to) .. name:sub(after)
      end
    end
    -- opened through a link that leads below the entry: that link will be dead
    local key = entry_key(name, folders)
    if key:find("^[/\\]", #old + 1) and same_path(key:sub(1, #old), old) then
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
