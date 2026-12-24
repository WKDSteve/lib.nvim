---@module 'lib.nvim.fs.quarantine'
--- Keep the bytes of a broken state file next to it: `<path>.corrupt`, then `.corrupt.2`, `.3`, …
---
--- A plugin that cannot decode a file it owns has to save those bytes before it writes a fresh one over them. One
--- fixed backup name loses a version either way: overwriting it drops the first broken file, keeping it drops every
--- later one.
---
---   * An existing backup is never overwritten: each one is made with an exclusive open
---     (`lib.nvim.fs.create_exclusive`), so two instances cannot take the same name either.
---   * A backup that already holds these very bytes is the answer: a caller that keeps loading the same broken file
---     gets no further copy per load.
---   * Whatever else sits on a backup name (a folder, a link, a dangling one too) is left alone and skipped; a link
---     is never read or written through.
---   * At most `max_copies` names are tried (default 100). When all are taken by other data the call fails: nothing
---     is deleted to make room.
---   * A failed write leaves no half backup.
---   * A backup is no more open than the original: the bytes of a `0600` file are not put into a `0644` one.
---
--- It copies, it does not move: `path` itself is never read, written, renamed or removed (only its mode is looked
--- up), so whatever goes wrong the original stays where it is. Replacing it is the caller's step, and only after
--- `ok` is `true`.
---
--- It never raises; bad arguments are answered as a failure.
---
--- Moved here from the private `keep_corrupt` of `lib.nvim.cache.disk`.
---
---```lua
--- local quarantine = require("lib.nvim.fs.quarantine")
--- local backup_path, ok, err = quarantine(path, bytes)
--- if ok then
---   -- the bytes are safe in backup_path: a fresh file may replace path
--- end
---```

local create = require("lib.nvim.fs.create_exclusive")
local read_bounded = require("lib.nvim.fs.read_bounded")

local uv = vim.uv or vim.loop

---@class Lib.Fs.QuarantineOpts
---@field max_copies? integer  Highest number of backup names to use per file (default 100).

local DEFAULT_MAX_COPIES = 100

---@param backup_path string
---@param content string
---@return boolean  # a regular file (no link) with exactly these bytes
local function holds(backup_path, content)
  -- another size is other data: not read, a caller may load the same broken file many times
  local stat = uv.fs_lstat(backup_path)
  if not stat or stat.size ~= #content then
    return false
  end
  -- refuses a link and a folder before reading
  return read_bounded(backup_path, #content, { follow_symlinks = false }) == content
end

---Permission bits for a backup of `path`: group and others get what the original gives them at most. The owner can
---always read and write it (Windows would make a file without the write bit read-only).
---@param path string
---@return integer|nil  # `nil` when there is no original: the default of `create_exclusive`
local function backup_mode(path)
  local stat = uv.fs_stat(path)
  if not stat then
    return nil
  end
  return bit.bor(bit.band(stat.mode, 438), 384) -- at most 0666, at least 0600
end

---@param path string  # the broken file; the backups are named after it
---@param content string  # its bytes, as read in binary mode
---@param opts? Lib.Fs.QuarantineOpts
---@return string|nil backup_path  # the file that holds the bytes; on a failure the one that could not be written, or `nil` when none was tried
---@return boolean ok
---@return string|nil err
return function(path, content, opts)
  if type(path) ~= "string" or type(content) ~= "string" then
    return nil, false, "invalid arguments: path and content must be strings"
  end
  -- an empty name or a trailing separator would put a hidden `.corrupt` inside a folder
  if path == "" or path:find("\0", 1, true) or path:find("[/\\]$") then
    return nil, false, "invalid arguments: the path names no file"
  end
  if opts ~= nil and type(opts) ~= "table" then
    return nil, false, "invalid arguments: opts must be a table"
  end
  local max_copies = opts and opts.max_copies or DEFAULT_MAX_COPIES
  if type(max_copies) ~= "number" or not (max_copies >= 1 and max_copies < math.huge) then
    return nil, false, "invalid arguments: max_copies must be a number of at least 1"
  end

  -- flushed: the file that replaces the original is (`fs.write.atomic`), and a power cut must not leave that
  -- one whole beside an empty backup
  local create_opts = { mode = backup_mode(path), sync = true }
  for n = 1, math.floor(max_copies) do
    local backup_path = path .. ".corrupt" .. (n > 1 and ("." .. n) or "")
    if not uv.fs_lstat(backup_path) then
      local made, err = create(backup_path, content, create_opts)
      if made then
        return backup_path, true, nil
      end
      if not create.is_exists(err) then
        return backup_path, false, err
      end
      -- another instance took the name just now: it may have saved these very bytes
    end
    if holds(backup_path, content) then
      return backup_path, true, nil
    end
  end
  return nil,
    false,
    ("all %d backup names of %s are taken by other data"):format(math.floor(max_copies), path)
end
