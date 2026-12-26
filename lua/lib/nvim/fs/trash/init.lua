---@module 'lib.nvim.fs.trash'
--- Cross-platform "send to trash/recycle bin" (not a permanent delete).
---
--- Dispatches to the OS-native trash mechanism: `Microsoft.VisualBasic
--- .FileIO.FileSystem` via PowerShell on native Windows, Finder via
--- `osascript` on macOS, and `gio trash` / `trash-put` on Linux (and WSL,
--- when a Linux desktop trash implementation is available). When none of
--- those are available on Linux, falls back to moving the entry into the
--- XDG trash directory directly — see the `M.trash`/`M.trash_blocking` docs
--- below for the limitation that entails.
---
---```lua
--- local trash = require("lib.nvim.fs.trash")
---
--- trash.trash("/tmp/some_file.txt", function(ok, err)
---   if not ok then vim.notify(err, vim.log.levels.ERROR) end
--- end)
---
--- local ok, err = trash.trash_blocking("/tmp/some_dir")
---```
---
--- **Windows** says "done" also for an item it deleted for good, because the drive has no Recycle Bin (a network drive,
--- a USB stick), the bin is switched off, the item is larger than the bin, or something in a folder has a path of 260
--- characters or more. Here such an item stays where it is, and
--- the third value has `no_trash` set: only then does it make sense to ask whether it may go for good. See
--- `lib.nvim.fs.trash.recycle_bin`.

require("lib.nvim.fs.trash.@types")

local run = require("lib.nvim.cross.run")
local run_argv = require("lib.nvim.cross.run_argv")
local recycle_bin = require("lib.nvim.fs.trash.recycle_bin")
local is_windows = require("lib.nvim.cross.platform.is_windows")
local is_macos = require("lib.nvim.cross.platform.is_macos")
local is_linux = require("lib.nvim.cross.platform.is_linux")
local is_wsl = require("lib.nvim.cross.platform.is_wsl")

local ps_escape = require("lib.nvim.cross.powershell").escape_single

local uv = vim.uv or vim.loop

local M = {}

local sh_quote = require("lib.nvim.cross.shell_quote.single")

-- The path is an argument of the script, never part of its text.
local MACOS_SCRIPT = [[
on run argv
  set thePath to POSIX file (item 1 of argv)
  tell application "Finder" to delete thePath
end run]]

---@internal
---@param path string
---@return string[] argv
local function macos_argv(path)
  -- absolute, so that a name with a leading "-" is no option of osascript
  if path:sub(1, 1) ~= "/" then
    path = uv.cwd() .. "/" .. path
  end
  return { "osascript", "-e", MACOS_SCRIPT, path }
end

---@internal
---Directory that holds trashed files for the XDG fallback.
---@return string
local function xdg_trash_files_dir()
  local xdg = vim.env.XDG_DATA_HOME
  local base = (xdg ~= nil and xdg ~= "") and xdg or (vim.env.HOME .. "/.local/share")
  return base .. "/Trash/files"
end

---@internal
---Where the fallback moves `path`: a name that is still free in the trash, numbered as `gio trash` does
---(`x.2.txt`). `fs_rename` would silently replace an earlier trashed file of the same name. A name with a note in
---`info/` is taken, too: the note is about another file, and a restore of that one would bring this one.
---@param trash_dir string
---@param path string
---@return string path  without a trailing slash
---@return string dest
local function xdg_trash_target(trash_dir, path)
  path = #path > 1 and path:gsub("/+$", "") or path
  local name = vim.fn.fnamemodify(path, ":t")
  local stem, ext = name:match("^(.+)(%.[^.]*)$")
  local info_dir = trash_dir:gsub("files$", "info")
  local free, n = name, 1
  while
    uv.fs_lstat(trash_dir .. "/" .. free)
    or uv.fs_lstat(info_dir .. "/" .. free .. ".trashinfo")
  do
    n = n + 1
    free = ("%s.%d%s"):format(stem or name, n, ext or "")
  end
  return path, trash_dir .. "/" .. free
end

---@internal
---Fallback: move `path` into the XDG trash directory via `fs_rename`.
---NOTE: this does not write the accompanying `.trashinfo` metadata that real
---trash implementations use, so "restore from trash" UIs may not show the
---original path — an accepted limitation of this fallback path only.
---@param path string
---@return boolean ok
---@return string|nil err
local function xdg_fallback_blocking(path)
  local trash_dir = xdg_trash_files_dir()
  local ok_mkdir, err_mkdir = pcall(vim.fn.mkdir, trash_dir, "p")
  if not ok_mkdir then
    return false, "mkdir failed: " .. tostring(err_mkdir)
  end

  local source, dest = xdg_trash_target(trash_dir, path)
  local ok, err = uv.fs_rename(source, dest)
  if not ok then
    return false, "fs_rename failed: " .. tostring(err)
  end
  return true, nil
end

---@internal
---Fallback: move `path` into the XDG trash directory, asynchronously.
---@param path string
---@param cb fun(ok: boolean, err: string|nil)
local function xdg_fallback_async(path, cb)
  local trash_dir = xdg_trash_files_dir()
  local ok_mkdir, err_mkdir = pcall(vim.fn.mkdir, trash_dir, "p")
  if not ok_mkdir then
    vim.schedule(function()
      cb(false, "mkdir failed: " .. tostring(err_mkdir))
    end)
    return
  end

  local source, dest = xdg_trash_target(trash_dir, path)
  uv.fs_rename(source, dest, function(err)
    vim.schedule(function()
      cb(err == nil, err)
    end)
  end)
end

---@internal
---Build the Linux trash command to run, or `nil` if only the fallback applies.
---@param path string
---@return string|nil cmd
local function linux_cmd(path)
  if vim.fn.executable("gio") == 1 then
    return "gio trash -- " .. sh_quote(path)
  end
  if vim.fn.executable("trash-put") == 1 then
    return "trash-put -- " .. sh_quote(path)
  end
  return nil
end

---Send `path` to the OS trash/recycle bin, asynchronously. `cb` runs on the main loop.
---@param path string
---@param cb fun(ok: boolean, err: string|nil, result: Lib.Fs.Trash.Result|nil)  `result`: on Windows, see the header
function M.trash(path, cb)
  if is_windows() and not is_wsl() then
    recycle_bin.send({ path }, function(results)
      cb(results[1].ok, results[1].err, results[1])
    end)
    return
  end

  if is_macos() then
    run_argv.run_async_captured(macos_argv(path), function(ok, output, _, stderr)
      -- a program that could not be started is reported as the output
      local err = (stderr or "") ~= "" and stderr or output
      cb(ok, not ok and (err ~= "" and err or "trash failed") or nil)
    end)
    return
  end

  if is_linux() or is_wsl() then
    local cmd = linux_cmd(path)
    if cmd then
      -- `run.run` answers in the libuv callback, where the caller may not touch a buffer
      run.run(
        cmd,
        vim.schedule_wrap(function(ok, res)
          cb(ok, not ok and (res.stderr ~= "" and res.stderr or "trash failed") or nil)
        end)
      )
      return
    end
    xdg_fallback_async(path, cb)
    return
  end

  cb(false, "unsupported platform")
end

---Send `path` to the OS trash/recycle bin, synchronously.
---@param path string
---@return boolean ok
---@return string|nil err
---@return Lib.Fs.Trash.Result|nil result  On Windows, see the header.
function M.trash_blocking(path)
  if is_windows() and not is_wsl() then
    local result ---@type Lib.Fs.Trash.Result
    recycle_bin.send({ path }, function(results)
      result = results[1]
    end, { blocking = true })
    return result.ok, result.err, result
  end

  if is_macos() then
    return run_argv.run_blocking(macos_argv(path))
  end

  if is_linux() or is_wsl() then
    local cmd = linux_cmd(path)
    if cmd then
      local res = run.run_blocking(cmd)
      if res.code == 0 then
        return true, nil
      end
      return false, (res.stderr ~= "" and res.stderr) or "trash failed"
    end
    return xdg_fallback_blocking(path)
  end

  return false, "unsupported platform"
end

---Send all of `paths` to the trash, asynchronously: on Windows with one program, elsewhere one after the other. One
---that fails does not stop the rest.
---@param paths string[]
---@param cb fun(results: Lib.Fs.Trash.Result[])  On the main loop; one per path, same order.
function M.trash_many(paths, cb)
  if is_windows() and not is_wsl() then
    return recycle_bin.send(paths, cb)
  end
  local results = {}
  local function step()
    local path = paths[#results + 1]
    if not path then
      return cb(results)
    end
    M.trash(path, function(ok, err)
      results[#results + 1] = { ok = ok, err = err }
      vim.schedule(step)
    end)
  end
  vim.schedule(step)
end

---What lies at `path`, to be compared later with `is_same`: something else may take its place while a question is open.
---nil when there is nothing.
---@param path string
---@return Lib.Fs.Trash.Identity?
function M.identity(path)
  local stat = uv.fs_lstat(path)
  if not stat then
    return nil
  end
  return {
    type = stat.type,
    dev = stat.dev,
    ino = stat.ino,
    size = stat.size,
    mtime = stat.mtime,
    ctime = stat.ctime,
    birthtime = stat.birthtime,
  }
end

---From here on a number may stand for several file numbers (Windows' are often that large).
local EXACT = 2 ^ 53

---Whether `path` is still what `identity` saw: the same item, a file also not written to. false for no identity.
---
---An identity is from before, so `lib.nvim.fs.same_file` (two looks of one moment) is not for it. Where the file
---number does not name the item (rounded, or none), nothing about it may have changed: what was made or moved there
---since has another change time. A folder that was written to is refused then, too.
---@param path string
---@param id Lib.Fs.Trash.Identity?
---@return boolean
function M.is_same(path, id)
  local now = id and M.identity(path)
  if not id or not now then
    return false
  end
  if id.type ~= now.type or id.dev ~= now.dev or id.ino ~= now.ino then
    return false
  end
  -- a number with its highest bit set (NTFS) can arrive negative
  local named = id.ino ~= 0 and math.abs(id.ino) < EXACT
  if named and id.type == "directory" then
    return true
  end
  if id.size ~= now.size or not vim.deep_equal(id.mtime, now.mtime) then
    return false
  end
  return named
    or (vim.deep_equal(id.ctime, now.ctime) and vim.deep_equal(id.birthtime, now.birthtime))
end

---Delete what has no trash, after the person agreed that it goes for good. Only what the question was about: when
---something else lies there by now, or it was written to, it stays.
---
---A file is unlinked: not the call that would take a folder with all that is in it. A folder or a link is handed to
---Windows once more, because there may be a bin after all; only one that would push others out of the bin (`"full"`) is
---deleted without it.
---@param path string
---@param no_trash Lib.Fs.Trash.NoTrash  Of its result.
---@param id Lib.Fs.Trash.Identity?  What the question was about.
---@param cb fun(result: Lib.Fs.Trash.Result)  On the main loop, never before the call has returned.
function M.for_good(path, no_trash, id, cb)
  local result
  if not M.is_same(path, id) then
    result = { ok = false, err = "it is not what the question was about any more", path = path }
  elseif id.type == "file" then
    local ok, err = uv.fs_unlink(path)
    result = ok and { ok = true } or { ok = false, err = tostring(err), path = path }
  else
    local how = no_trash == "full" and { for_good = true } or { unchecked = true }
    return recycle_bin.send({ path }, function(results)
      cb(results[1])
    end, how)
  end
  vim.schedule(function()
    cb(result)
  end)
end

---@internal
---PowerShell that puts the newest recycle-bin entry deleted from `path` back.
---
---Locale independent on purpose: the bin is read through `Shell.Application`
---(`NameSpace(10)`) and each entry through the canonical property names
---`System.Recycle.DeletedFrom` / `System.Recycle.DateDeleted`, never through
---the localized column headers or the localized "Restore" verb. The entry is
---restored by moving its `$R...` payload to the original path and deleting
---the `$I...` metadata twin, which is what Explorer does. Refuses to
---overwrite.
---@param path string
---@return string
local function windows_restore_cmd(path)
  local script = [[
$ErrorActionPreference = 'Stop'
try {
  $orig = '__PATH__'
  $dir = [IO.Path]::GetDirectoryName($orig)
  $longDir = '__LONGDIR__'
  $leaf = [IO.Path]::GetFileName($orig)
  if (Test-Path -LiteralPath $orig) { throw "destination exists: $orig" }
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { throw "parent directory is gone: $dir" }
  $bin = (New-Object -ComObject Shell.Application).NameSpace(10)
  $best = $null; $bestDate = [datetime]::MinValue
  foreach ($it in $bin.Items()) {
    $from = $it.ExtendedProperty('System.Recycle.DeletedFrom')
    if (-not $from) { continue }
    $from = $from.TrimEnd('\')
    if ($from -ine $dir.TrimEnd('\') -and $from -ine $longDir.TrimEnd('\')) { continue }
    $ext = [IO.Path]::GetExtension($it.Path)
    $name = $it.Name
    if ($ext -and -not $name.EndsWith($ext, [StringComparison]::OrdinalIgnoreCase)) { $name += $ext }
    if ($name -ine $leaf) { continue }
    $when = $it.ExtendedProperty('System.Recycle.DateDeleted')
    if ($null -eq $best -or $when -gt $bestDate) { $best = $it; $bestDate = $when }
  }
  if ($null -eq $best) { throw "not in the recycle bin: $orig" }
  $payload = $best.Path
  $meta = Join-Path (Split-Path $payload) ('$I' + (Split-Path $payload -Leaf).Substring(2))
  Move-Item -LiteralPath $payload -Destination $orig
  Remove-Item -LiteralPath $meta -Force -ErrorAction SilentlyContinue
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  exit 1
}
]]
  -- The bin records the long form of the folder (`C:\Users\runneradmin\...`);
  -- `path` may carry an 8.3 short name (`C:\Users\RUNNER~1\...`, what
  -- `tempname()` gives on some machines). fs_realpath resolves the folder to
  -- its long form; both forms are accepted.
  local parent = vim.fs.dirname(path)
  local long_dir = (parent and uv.fs_realpath(parent)) or parent or ""
  return (
    script
      :gsub("__PATH__", function()
        return ps_escape(path)
      end)
      :gsub("__LONGDIR__", function()
        return ps_escape(long_dir)
      end)
  )
end

---@internal
---Restore from the XDG trash (`files/` + `info/*.trashinfo`): the newest entry
---whose `Path=` is `path`. Entries the fallback above wrote have no
---`.trashinfo` and cannot be found.
---@param path string
---@return boolean ok
---@return string|nil err
local function xdg_restore_blocking(path)
  local xdg = vim.env.XDG_DATA_HOME
  local base = (xdg ~= nil and xdg ~= "") and xdg or (vim.env.HOME .. "/.local/share")
  local info_dir, files_dir = base .. "/Trash/info", base .. "/Trash/files"
  -- Both are real names: with `$NAME` expanded, `a/$X.md` also matched the entry of another file.
  local literal = { expand_env = false }
  local wanted = vim.fs.normalize(path, literal)

  local best, best_date
  for name, kind in vim.fs.dir(info_dir) do
    if kind == "file" and name:match("%.trashinfo$") then
      -- an entry that cannot be read is no reason to give up on the others (`readfile` raises)
      local read_ok, lines = pcall(vim.fn.readfile, info_dir .. "/" .. name)
      local orig, date
      for _, line in ipairs(read_ok and lines or {}) do
        local p = line:match("^Path=(.*)$")
        if p then
          -- the spec percent-encodes the path
          orig = vim.fs.normalize((p:gsub("%%(%x%x)", function(h)
            return string.char(tonumber(h, 16))
          end)), literal)
        end
        date = line:match("^DeletionDate=(.*)$") or date
      end
      if orig == wanted and (best == nil or (date or "") > (best_date or "")) then
        local payload = name:gsub("%.trashinfo$", "")
        -- the note of a file that is gone from the trash hides no older copy
        if uv.fs_lstat(files_dir .. "/" .. payload) then
          best, best_date = payload, date
        end
      end
    end
  end
  if not best then
    return false, "not in the trash: " .. path
  end
  -- lstat, not stat: a dangling symlink at `path` stats as missing.
  if uv.fs_lstat(path) then
    return false, "destination exists: " .. path
  end
  -- `excl`: what turns up at `path` between the look above and the move is not replaced either
  local ok, err =
    require("lib.nvim.cross.fs.mutate").rename_file(files_dir .. "/" .. best, path, { excl = true })
  if not ok then
    if tostring(err):match("^EEXIST") then
      return false, "destination exists: " .. path
    end
    return false, "fs_rename failed: " .. tostring(err)
  end
  vim.fn.delete(info_dir .. "/" .. best .. ".trashinfo")
  return true, nil
end

---Put the newest trashed copy of `path` back at `path`, synchronously: the
---counterpart of `trash_blocking`. Windows (recycle bin, any system language)
---and Linux (XDG trash with `.trashinfo`). Never overwrites: an existing
---`path` is an error. macOS has no scriptable restore and answers
---"unsupported platform".
---@param path string absolute original path
---@return boolean ok
---@return string|nil err
function M.restore_blocking(path)
  if is_windows() and not is_wsl() then
    local res = run.run_blocking(windows_restore_cmd(path))
    if res.code == 0 then
      return true, nil
    end
    return false, vim.trim(res.stderr or "") ~= "" and vim.trim(res.stderr) or "restore failed"
  end
  if is_linux() or is_wsl() then
    return xdg_restore_blocking(path)
  end
  return false, "unsupported platform"
end

---Asynchronous `restore_blocking`; `cb` runs on the main loop.
---@param path string
---@param cb fun(ok: boolean, err: string|nil)
function M.restore(path, cb)
  if is_windows() and not is_wsl() then
    run.run(
      windows_restore_cmd(path),
      vim.schedule_wrap(function(ok, res)
        local err = vim.trim(res.stderr or "")
        cb(ok, not ok and (err ~= "" and err or "restore failed") or nil)
      end)
    )
    return
  end
  local ok, err = M.restore_blocking(path)
  vim.schedule(function()
    cb(ok, err)
  end)
end

---@type Lib.Fs.Trash
return M
