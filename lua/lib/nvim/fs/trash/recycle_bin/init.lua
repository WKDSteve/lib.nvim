---@module 'lib.nvim.fs.trash.recycle_bin'
--- Send items to the Windows Recycle Bin, from Windows or from WSL, without losing one.
---
--- Windows reports success for an item it deleted for good, because the drive has no Recycle Bin (a network drive with
--- a letter, a USB stick), the bin is switched off, the item is larger than the bin, or something in a folder has a path
--- of 260 characters or more. So:
---
---   * A file gets a second hard link beside it while the program runs. A move into the bin keeps both links; after a
---     delete the one beside is one short, and becomes the file again.
---     That count is only believed where it is Windows' own, on a drive of this machine. Over the network and from WSL it
---     can be an old one: there a file is only sent like a folder, and its second link stays when anything is unclear.
---   * A folder, a symlink, and a file on a file system without hard links have no such safety. They are only sent when
---     the drive is sure to have a bin that is large enough. The program itself finds that out, there is no second one.
---     In doubt the item stays where it is.
---   * What is sent together has to fit into the bin together. Otherwise the last ones would push out the first.
---
--- What stays for want of a bin has `no_trash` in its result. Asking the person, and what to do with a yes, is up to the
--- caller.

require("lib.nvim.fs.trash.@types")
require("lib.nvim.fs.trash.recycle_bin.@types")

local fsops = require("lib.nvim.cross.fs.mutate")
local is_windows = require("lib.nvim.cross.platform.is_windows")
local is_wsl = require("lib.nvim.cross.platform.is_wsl")
local literal = require("lib.nvim.fs.literal")
local ps_escape = require("lib.nvim.cross.powershell").escape_single
local run_argv = require("lib.nvim.cross.run_argv")
local same_file = require("lib.nvim.fs.same_file")

local uv = vim.uv or vim.loop

local M = {}

-- ── the script ────────────────────────────────────────────────────────────────

-- PowerShell: `Get-Bin 'C'`, how many bytes an item may have to be sure to go to the Recycle Bin of that drive, 0 when
-- there is none. Only a fixed drive has one (a USB hard disk is one, a stick is not), unless it is switched off, for the
-- drive ("Don't move files to the Recycle Bin") or by a policy. A key or a value that is not there is Windows' own
-- default, the bin is on; whatever cannot be found out or read means no. `OpenSubKey` tells the two apart: nothing for a
-- missing key, an exception for one that may not be read.
-- No double quote in any of this: the script is one argument of a command line.
local GET_BIN = table.concat({
  [[function Read-Setting($hive, $path, $name) {]],
  [[$key = $hive.OpenSubKey($path); if ($null -eq $key) { return 0 };]],
  [[$value = $key.GetValue($name); if ($null -eq $value) { return 0 }; return [int64]$value };]],
  [[function Get-Bin($l) { $ErrorActionPreference = 'Stop'; try {]],
  [[$info = New-Object IO.DriveInfo $l; if ($info.DriveType -ne 'Fixed') { return 0 };]],
  [[$user = [Microsoft.Win32.Registry]::CurrentUser; $all = [Microsoft.Win32.Registry]::LocalMachine;]],
  [[$base = 'Software\Microsoft\Windows\CurrentVersion';]],
  [[foreach ($hive in $user, $all) {]],
  [[if ((Read-Setting $hive ($base + '\Policies\Explorer') 'NoRecycleFiles') -ne 0) { return 0 } };]],
  [[$volume = (mountvol.exe ($l + ':\') /L | Out-String).Trim();]],
  [[if ($LASTEXITCODE -ne 0 -or $volume -notmatch '^\\\\\?\\Volume(\{[0-9a-fA-F-]+\})\\$') { return 0 };]],
  [[$path = $base + '\Explorer\BitBucket\Volume\' + $Matches[1];]],
  [[if ((Read-Setting $user $path 'NukeOnDelete') -ne 0) { return 0 };]],
  [[$max = 1MB * (Read-Setting $user $path 'MaxCapacity');]],
  -- not set yet: Windows starts with 5 % of the drive, and more on a small one
  [[if ($max -le 0) { $max = [int64]($info.TotalSize / 20) };]],
  [[return $max } catch { return 0 } }; ]],
}, " ")

-- PowerShell: `Get-Size 'C:\dir' $room`, the size of all files in a folder, or -1 when they do not fit into `$room`. It
-- stops there. With the delete, a folder of 50 000 files takes about 20 s (measured on Windows, 2026-12-24).
-- -2 is "nobody can tell": it cannot be read, or it holds a file with a path of 260 characters or more, and
-- then Windows deletes the whole folder for good (measured: 259 goes to the bin, 261 does not). `$long` is what the path
-- is longer than written, for a short name like `RUNNER~1`. A link or a junction to a folder is not followed: only the link
-- goes to the bin. Any other folder with a reparse point (OneDrive) holds files of its own and is counted; Windows
-- PowerShell tells the two apart since 5.0.
local GET_SIZE = table.concat({
  [[function Get-Size($path, $room, $long) { $ErrorActionPreference = 'Stop'; try {]],
  [[if ($PSVersionTable.PSVersion.Major -lt 5) { return -2 };]],
  [[$sum = [int64]0; $todo = New-Object Collections.Stack; $todo.Push((New-Object IO.DirectoryInfo $path));]],
  [[while ($todo.Count -gt 0) { foreach ($e in $todo.Pop().EnumerateFileSystemInfos()) {]],
  [[if ($e.FullName.Length + $long -ge 260) { return -2 };]],
  [[if ($e -is [IO.FileInfo]) { $sum += $e.Length; if ($sum -ge $room) { return -1 } }]],
  [[elseif (-not ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $e.LinkType) { $todo.Push($e) } } };]],
  [[return $sum } catch { return -2 } }; ]],
}, " ")

-- What of the bins this very run has filled, by drive. A script that follows gets what the one before it said.
local USED_NONE = "$used = @{}; "

-- Every item has its own try/catch: one that fails does not stop the rest. VisualBasic's FileSystem, not Explorer's
-- "delete" verb: that one asks "Are you sure ...?" in a window nobody sees.
--
-- `$room` is the size of the bin without what this run has put into it. What was in it before does not count: Windows
-- makes room by throwing out the oldest items, and that must not reach the ones of this run. A `Held` item has its
-- second link where there is no bin, so a bin of size 0 does not stop it.
local SEND = table.concat({
  [[$bins = @{}; Add-Type -AssemblyName Microsoft.VisualBasic; $fs = [Microsoft.VisualBasic.FileIO.FileSystem];]],
  [[[array]$results = foreach ($t in $targets) { try { $d = $t.Drive; $n = $t.Size;]],
  [[if ($d) { if (-not $bins.ContainsKey($d)) { $bins[$d] = Get-Bin $d };]],
  [[$room = $bins[$d] - $used[$d]; if ($t.Folder) { $n = Get-Size $t.Path $room $t.Long };]],
  [[if (-not $t.Held -and $t.Path.Length + $t.Long -ge 260) { $n = -2 };]],
  [[if (($n -lt 0 -or $n -ge $room) -and -not ($t.Held -and $bins[$d] -eq 0)) {]],
  [[@{Ok=$false;NoBin=$true;Full=($n -ne -2 -and $used[$d] -gt 0)}; continue } };]],
  [[$how = if ($t.Gone) { 'DeletePermanently' } else { 'SendToRecycleBin' };]],
  [[if ($t.IsDir) { $fs::DeleteDirectory($t.Path, 'OnlyErrorDialogs', $how) }]],
  [[else { $fs::DeleteFile($t.Path, 'OnlyErrorDialogs', $how) };]],
  [[if ($d) { $used[$d] += $n };]],
  [[@{Ok=$true;Drive=$d;Size=$n} } catch { @{Ok=$false;Err=$_.Exception.Message} } };]],
  -- `[array]` and `-InputObject`: one result is a list, too
  [[ConvertTo-Json -InputObject $results -Compress]],
}, " ")

-- A command line of Windows ends at 32767 characters.
local MAX_SCRIPT = 30000

---@internal
---@param t Lib.Fs.RecycleBin.Target
---@return string
local function item_text(t)
  local more = t.gone and ";Gone=$true" or ""
  if t.bin then
    more = more
      .. (";Drive='%s';Size=%d;Folder=$%s;Held=$%s;Long=%d"):format(
        t.bin.letter,
        t.bin.size,
        tostring(t.bin.folder),
        tostring(t.bin.held or false),
        t.bin.long or 0
      )
  end
  return ("@{Path='%s';IsDir=$%s%s}"):format(ps_escape(t.path), tostring(t.is_dir), more)
end

---@internal
---The scripts that send `targets`: one, more only when that would be too long for a command line.
---@param targets Lib.Fs.RecycleBin.Target[]
---@return { text: string, count: integer }[]
function M._scripts(targets)
  local out, items, length = {}, {}, 0
  local look, add_up = "", ""
  for _, t in ipairs(targets) do
    look = t.bin and GET_BIN or look
    add_up = t.bin and t.bin.folder and GET_SIZE or add_up
  end
  local room = MAX_SCRIPT - #USED_NONE - #look - #add_up - #SEND
  local function flush()
    if #items > 0 then
      local list = "$targets = @(" .. table.concat(items, ",") .. "); "
      out[#out + 1] = { text = USED_NONE .. look .. add_up .. list .. SEND, count = #items }
      items, length = {}, 0
    end
  end
  for _, t in ipairs(targets) do
    local text = item_text(t)
    if length + #text > room then
      flush()
    end
    items[#items + 1] = text
    length = length + #text + 1
  end
  flush()
  return out
end

---What is said of an item that was not sent, because it may be deleted for good.
---@return Lib.Fs.Trash.Result
local function unsure()
  return {
    ok = false,
    err = "it is not certain that there is a trash for it, so it was left alone",
    no_trash = "unsure",
  }
end

---What is said of an item that would push others of the same run out of the bin.
---@return Lib.Fs.Trash.Result
local function full()
  return {
    ok = false,
    err = "the Recycle Bin is too small for all of them together, so it was left alone",
    no_trash = "full",
  }
end

---@internal
---@param argv string[]
---@param opts Lib.Fs.RecycleBin.Opts
---@param done fun(ok: boolean, stdout: string, why: string, late: boolean)  `late`: ended by the timeout
local function run(argv, opts, done)
  local function answer(ok, stdout, stderr, code)
    local why = vim.trim(stderr or "")
    done(ok, stdout or "", why ~= "" and why or vim.trim(stdout or ""), code == 124)
  end
  local how = { timeout_ms = opts.timeout_ms }
  if opts.blocking then
    local res = run_argv.run_blocking_result(argv, nil, how)
    return answer(res.ok, res.stdout, res.stderr, res.code)
  end
  run_argv.run_async_captured(argv, function(ok, stdout, code, stderr)
    answer(ok, stdout, stderr, code)
  end, nil, how)
end

---@internal
---`step(i, next)` for each `i` up to `count`, one after the other, then `done`.
local function each(count, step, done)
  local i = 0
  local function next_one()
    i = i + 1
    if i > count then
      return done()
    end
    step(i, next_one)
  end
  next_one()
end

---@internal
---Start the program for `targets`, which are sent as they are.
---@param targets Lib.Fs.RecycleBin.Target[]
---@param opts Lib.Fs.RecycleBin.Opts
---@param cb fun(results: Lib.Fs.Trash.Result[])
local function start(targets, opts, cb)
  local results, used = {}, {}
  local scripts = M._scripts(targets)
  local exe = is_wsl() and "powershell.exe"
    or require("lib.nvim.cross.executable").powershell("powershell")
  each(#scripts, function(n, next_one)
    local script, filled = scripts[n], {}
    for letter, bytes in pairs(used) do
      filled[#filled + 1] = ("%s=[int64]%.0f"):format(letter, bytes)
    end
    local text = "$used = @{"
      .. table.concat(filled, ";")
      .. "}; "
      .. script.text:sub(#USED_NONE + 1)
    run(
      { exe, "-NoProfile", "-NonInteractive", "-Command", text },
      opts,
      function(ok, stdout, why, late)
        local decoded, list = pcall(vim.json.decode, stdout)
        local whole ---@type string?
        if not ok then
          whole = "PowerShell failed: " .. (why ~= "" and why or "no reason given")
        elseif not decoded or type(list) ~= "table" then
          whole = "the answer of PowerShell could not be read"
        end
        for i = 1, script.count do
          local item = not whole and type(list[i]) == "table" and list[i] or {}
          if item.Ok == true then
            results[#results + 1] = { ok = true }
            if type(item.Drive) == "string" and type(item.Size) == "number" then
              used[item.Drive] = (used[item.Drive] or 0) + item.Size
            end
          elseif item.NoBin == true then
            results[#results + 1] = item.Full == true and full() or unsure()
          else
            local err = type(item.Err) == "string" and item.Err or "unknown error"
            results[#results + 1] = { ok = false, err = whole or err, late = late or nil }
          end
        end
        next_one()
      end
    )
  end, function()
    cb(results)
  end)
end

---@internal
---`wslpath -w` for each of `paths`.
---@param paths string[]
---@param opts Lib.Fs.RecycleBin.Opts
---@param cb fun(found: table<integer, string>)
local function windows_names(paths, opts, cb)
  local found = {}
  each(#paths, function(i, next_one)
    run({ "wslpath", "-w", paths[i] }, opts, function(ok, stdout)
      local name = stdout:gsub("[\r\n]+$", "")
      -- one that was ended by a signal is not ok, and has written half a path at most: that would be another item
      if ok and name ~= "" then
        found[i] = name
      end
      next_one()
    end)
  end, function()
    cb(found)
  end)
end

---@internal
---How much longer the folder of `path` really is than written: `C:/Users/RUNNER~1` counts with its long name. Bytes
---against characters, so rather too much.
---@param path string
---@return integer
local function longer(path)
  local dir = vim.fs.dirname(path)
  return math.max(0, #(uv.fs_realpath(dir) or dir) - vim.fn.strchars(dir))
end

---@internal
---Send `paths`, each only when its drive has a bin where `letters` has one for it.
---@param paths string[]
---@param letters table<integer, string>
---@param held table<integer, any>  Those with a second link: they may be sent where there is no bin at all.
---@param opts Lib.Fs.RecycleBin.Opts
---@param cb fun(results: Lib.Fs.Trash.Result[])
local function program(paths, letters, held, opts, cb)
  local function with(names)
    local results, targets, index = {}, {}, {}
    for i, path in ipairs(paths) do
      if names[i] then
        local stat = uv.fs_lstat(path)
        targets[#targets + 1] = {
          path = names[i],
          is_dir = vim.fn.isdirectory(path) == 1, -- also for a link to one
          bin = letters[i] and {
            letter = letters[i],
            size = stat and stat.type == "file" and stat.size or 0,
            folder = stat ~= nil and stat.type == "directory",
            long = longer(path),
            held = held[i] ~= nil,
          },
          gone = opts.for_good,
        }
        index[#targets] = i
      else
        results[i] = { ok = false, err = "wslpath knows no Windows name for it" }
      end
    end
    start(targets, opts, function(said)
      for n, i in ipairs(index) do
        results[i] = said[n]
      end
      cb(results)
    end)
  end
  if is_wsl() then
    return windows_names(paths, opts, with)
  end
  with(vim.tbl_map(function(path)
    return (path:gsub("/", "\\"))
  end, paths))
end

-- ── the drive ─────────────────────────────────────────────────────────────────

---Whether the Recycle Bin is the trash of `path`. In WSL only for what lies on a Windows drive (`/mnt/<letter>`): a file
---of the Linux file system reaches Windows as a network path, which has no Recycle Bin.
---@param path string
---@return boolean
function M.handles(path)
  if is_wsl() then
    return path:match("^/mnt/%a/") ~= nil or path:match("^/mnt/%a$") ~= nil
  end
  return is_windows()
end

---@internal
---The folder `path` really lies in, and the letter of its drive. No letter for a network path, also behind a mapped
---letter or a link.
---@param path string
---@return string? dir
---@return string? letter
local function drive(path)
  if is_windows() then
    path = (path:gsub("\\", "/"))
  end
  local dir = uv.fs_realpath(vim.fs.dirname(path))
  if not dir then
    return nil
  end
  return dir, (dir .. "/"):match(is_wsl() and "^/mnt/(%a)/" or "^(%a):[/\\]")
end

---Whether the number of links of `path` is always the true one: on a drive of this machine, seen from Windows. Over the
---network (SMB) and in WSL (`/mnt/<letter>`) attributes are cached, and a file that is gone can still have two.
---@param path string
---@return boolean
function M.counts_links(path)
  return not is_wsl() and select(2, drive(path)) ~= nil
end

---The letter of the drive `path` really lies on. nil when there is none (a network path, also behind a mapped letter
---or a link) or when another volume is mounted below that letter: nobody can tell then whether it has a bin.
---@param path string
---@return string?
function M.drive_of(path)
  local dir, letter = drive(path)
  if not dir or not letter then
    return nil
  end
  local top = uv.fs_stat(is_wsl() and "/mnt/" .. letter or letter .. ":/")
  local here = uv.fs_stat(dir)
  return top and here and top.dev == here.dev and letter:upper() or nil
end

-- ── the second link ───────────────────────────────────────────────────────────

---@internal
---Whether `st`, taken now, shows the file as `hold` saw it. The program may have moved files in between, and NTFS hands
---the creation time of the name on to what is moved there: so not `same_file`, only what a move leaves alone.
---@param h Lib.Fs.RecycleBin.Held
---@param st uv.fs_stat.result
---@return boolean
local function as_held(h, st)
  local was = h.stat
  return st.dev == was.dev
    and st.ino == was.ino
    and st.size == was.size
    and st.mtime.sec == was.mtime.sec
    and st.mtime.nsec == was.mtime.nsec
end

---@internal
---Whether `h.path` is there, asked for by opening it: attributes may be cached, an open is not.
---@param h Lib.Fs.RecycleBin.Held
---@param keep uv.fs_stat.result|nil  the second link as it is now
---@return boolean
local function opens(h, keep)
  local fd = uv.fs_open(h.path, "r", 0)
  if not fd then
    return false
  end
  local stat = uv.fs_fstat(fd)
  uv.fs_close(fd)
  if not stat then
    return false
  end
  if keep then
    return same_file(stat, keep, h.path, h.guard) == true
  end
  return as_held(h, stat)
end

---@internal
---Whether what lies at the held path is still the held file. The numbers alone do not tell: Windows' are often
---rounded, and another file at the path would cost the second link, which may be the last one.
---@param h Lib.Fs.RecycleBin.Held
---@param here uv.fs_stat.result|nil  the path as it is now
---@param keep uv.fs_stat.result|nil  the second link as it is now
---@return boolean|nil  nil: it cannot be told (then there still are two names, or the count is an old one)
local function in_place(h, here, keep)
  if not here or here.ino ~= h.ino or here.dev ~= h.dev then
    return false
  end
  if not keep then
    return as_held(h, here)
  end
  -- one of the two names is gone (an old count is too high, never too low): what is at the path is something else
  if keep.nlink < h.nlink then
    return false
  end
  -- both as they are now: a file written to meanwhile still is itself
  return same_file(keep, here, h.guard, h.path)
end

---Give every regular file of `paths` a second link. `settle` has to follow.
---@param paths string[]
---@param skip? table<integer, any>  Those with an entry here get none.
---@return table<integer, Lib.Fs.RecycleBin.Held> held  By the index in `paths`; nothing for one without that safety.
function M.hold(paths, skip)
  local linked, held = {}, {}
  for i, path in ipairs(paths) do
    local stat = uv.fs_lstat(path)
    if not (skip and skip[i]) and stat and stat.type == "file" then
      local guard = ("%s.keep-%d-%d"):format(path, uv.os_getpid(), uv.hrtime())
      linked[i] = uv.fs_link(path, guard) and guard or nil
    end
  end
  -- counted once all are there: two of `paths` can be links of one file
  for i, guard in pairs(linked) do
    local path_of = paths[i]
    local here, there = uv.fs_lstat(path_of), uv.fs_lstat(guard)
    -- the link was made just now: only what is surely another file (the path was swapped meanwhile) is none to hold.
    -- "Cannot be told" is the usual answer for a rounded file number, and the second link is what protects the file.
    if here and there and there.nlink >= 2 and same_file(here, there, path_of, guard) ~= false then
      held[i] = {
        path = paths[i],
        guard = guard,
        nlink = there.nlink,
        ino = there.ino,
        dev = there.dev,
        stat = there,
        sure = M.counts_links(paths[i]),
      }
    else
      uv.fs_unlink(guard)
    end
  end
  return held
end

---After the program: what became of each held file, which is put back where it would have been lost. This decides, not
---what the program said.
---@param held table<integer, Lib.Fs.RecycleBin.Held>
---@param results table<integer, Lib.Fs.Trash.Result>  What the program said.
---@return table<integer, Lib.Fs.Trash.Result>
function M.settle(held, results)
  local fate, out = {}, {}
  -- all are looked at before the first link is touched: two of them can be links of one file
  for i, h in pairs(held) do
    local here, keep = uv.fs_lstat(h.path), uv.fs_lstat(h.guard)
    local ok = results[i] ~= nil and results[i].ok
    local at_place = in_place(h, here, keep)
    -- Cannot be told, but the count is Windows' own and the file still has its two names: removing the second one
    -- loses nothing, whatever lies at the path.
    if at_place or (at_place == nil and h.sure) then
      -- not sure: only when it can be opened. After a timeout the program may still be at it, and take it yet.
      local late = results[i] ~= nil and results[i].late
      fate[i] = not late and (h.sure or opens(h, keep)) and "untouched" or "unclear"
    elseif at_place == nil then
      fate[i] = "unclear"
    elseif not keep then
      fate[i] = "unknown"
    elseif keep.nlink < h.nlink then
      fate[i] = "deleted" -- an old count is too high, never too low
    else
      -- not sure: only when the program says so, too; it was sent with the check for a bin
      fate[i] = (h.sure or ok) and "kept" or "unclear"
    end
  end
  for i, h in pairs(held) do
    local said = results[i] or {}
    if fate[i] == "untouched" then
      uv.fs_unlink(h.guard)
      local err = said.err or "it is still there after the trash program"
      out[i] = { ok = false, path = h.path, err = err }
    elseif fate[i] == "kept" then
      uv.fs_unlink(h.guard)
      out[i] = { ok = true }
    elseif fate[i] == "unclear" then
      -- the last link there may be: never removed
      out[i] = {
        ok = false,
        path = h.guard,
        err = "nobody can tell whether it is in the trash; it is kept as " .. h.guard,
      }
    elseif fate[i] == "unknown" then
      out[i] = { ok = false, err = "it is gone, and nobody can tell whether it is in the trash" }
    else
      -- something new at the old place is not overwritten: then the file stays under the other name
      local back = not uv.fs_lstat(h.path) and fsops.rename_file(h.guard, h.path)
      local err = "the trash program would have deleted it for good: there is no trash for it"
      if not back then
        err = err .. "; it is kept as " .. h.guard
      end
      out[i] = {
        ok = false,
        path = back and h.path or h.guard,
        err = err,
        no_trash = back and "put back" or nil,
      }
    end
  end
  return out
end

-- ── send ──────────────────────────────────────────────────────────────────────

---@internal
---`path` for comparing: Windows does not tell `A` from `a`, nor `\` from `/`.
---@param path string
---@return string
local function key(path)
  return vim.fn.tolower((path:gsub("\\", "/")))
end

---What the program has in hand: the items and their second links, as `key` has them.
---@type table<string, true>
local busy = {}

---How long Neovim waits for the program when it is left meanwhile (ms).
M.LEAVE_MS = 10000

---@internal
---When Neovim is left while the program runs, nobody would remove the second links, or put back what was deleted for
---good. So it waits a while. After that they stay: nothing is lost, `name.keep-…` is the file itself.
local function wait_when_leaving()
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("lib.nvim.fs.trash.recycle_bin", { clear = true }),
    callback = function()
      if next(busy) == nil then
        return
      end
      vim.api.nvim_echo({ { "Waiting for the Recycle Bin ..." } }, false, {})
      vim.cmd.redraw()
      vim.wait(M.LEAVE_MS, function()
        return next(busy) == nil
      end, 20)
    end,
  })
end

---@internal
---Whether Windows takes `path` for another item: it drops a dot or a blank at the end of a name, and `x.`, made in WSL,
---would send the `x` beside it.
---@param path string
---@return boolean
local function read_differently(path)
  for name in path:gmatch("[^/\\]+") do
    if name:find("[. ]$") and name ~= "." and name ~= ".." then
      return true
    end
  end
  return false
end

---@internal
---Whether one of two items is, or lies in, the other.
---@param a string  A `key`.
---@param b string  A `key`.
---@return boolean
local function touches(a, b)
  return a == b or vim.startswith(a, b .. "/") or vim.startswith(b, a .. "/")
end

---Whether `path`, something in it, or a folder it lies in is being sent right now. A second run on it, or on its second
---link, which a file list may show meanwhile, must not start.
---@param path string
---@return boolean
function M.in_hand(path)
  local mine = key(path)
  for other in pairs(busy) do
    if touches(mine, other) then
      return true
    end
  end
  return false
end

---@internal
---@param path string
---@return string  Absolute, without a trailing slash. A real name: nothing in it is expanded.
local function real_name(path)
  if not (path:find("^%a:[/\\]") or path:find("^[/\\]")) then
    path = literal.absolute(path:sub(1, 1) == "~" and "./" .. path or path)
  end
  local short = path:gsub("[/\\]+$", "")
  return short:find("[/\\]") and short or path
end

---Send all of `paths` to the Recycle Bin with one program, except that nothing is deleted for good. An item that stays
---for want of a bin has `no_trash` set in its result.
---@param paths string[]
---@param cb fun(results: Lib.Fs.Trash.Result[])  On the main loop; one per path, same order.
---@param opts? Lib.Fs.RecycleBin.Opts
function M.send(paths, cb, opts)
  opts = opts or {}
  local checked = not opts.unchecked and not opts.for_good
  paths = vim.tbl_map(real_name, paths)
  local results, letters = {}, {}
  local inside = {} ---@type table<integer, integer>  lies in, or is, another one of `paths`: goes with that one
  local keys = vim.tbl_map(key, paths)
  for i, path in ipairs(paths) do
    if not M.handles(path) then
      results[i] = { ok = false, err = "it is not on a Windows drive" }
    elseif not uv.fs_lstat(path) then
      results[i] = { ok = false, err = "there is no such file or folder" }
    elseif read_differently(path) then
      results[i] =
        { ok = false, err = "Windows reads a name that ends in a dot or a blank as another one" }
    elseif M.in_hand(path) then
      results[i] = { ok = false, err = "it is being deleted already" }
    else
      for n, other in ipairs(keys) do
        if n ~= i and (vim.startswith(keys[i], other .. "/") or (n < i and keys[i] == other)) then
          inside[i] = n
          break
        end
      end
    end
  end

  ---Whether the item may go; it needs a drive with a bin then.
  local function only_with_bin(i)
    letters[i] = M.drive_of(paths[i])
    if not letters[i] then
      results[i] = unsure()
    end
  end
  local skip = vim.tbl_extend("force", {}, inside, results)
  if checked then
    for i, path in ipairs(paths) do
      if not skip[i] and not M.counts_links(path) then
        only_with_bin(i)
        skip[i] = results[i]
      end
    end
  end
  local held = checked and M.hold(paths, skip) or {}
  local sent, index, sent_letters, sent_held, taken = {}, {}, {}, {}, {}
  for i, path in ipairs(paths) do
    if checked and not skip[i] and not held[i] and not letters[i] then
      only_with_bin(i)
    end
    if not results[i] and not inside[i] then
      sent[#sent + 1] = path
      index[#sent] = i
      sent_letters[#sent] = letters[i]
      sent_held[#sent] = held[i] and not letters[i] or nil
      taken[#taken + 1] = keys[i]
      taken[#taken + 1] = held[i] and key(held[i].guard) or nil
    end
  end
  -- what goes to the bin together must fit into it together: files count, too
  if checked and #sent > 1 then
    for n in pairs(sent_held) do
      sent_letters[n] = M.drive_of(sent[n])
    end
  end
  for _, path in ipairs(taken) do
    busy[path] = true
  end

  if #sent > 0 and not opts.blocking then
    wait_when_leaving()
  end

  local answered = false
  local function settle(said)
    if answered then
      return
    end
    answered = true
    for n, i in ipairs(index) do
      results[i] = said[n] or { ok = false, err = "unknown error" }
    end
    -- not sent for want of a bin: nothing to find out
    for i, h in pairs(held) do
      if results[i].no_trash then
        uv.fs_unlink(h.guard)
        held[i] = nil
      end
    end
    for i, result in pairs(M.settle(held, results)) do
      results[i] = result
    end
    for i in pairs(inside) do
      local n = i
      while inside[n] do
        n = inside[n]
      end
      results[i] = vim.deepcopy(results[n])
    end
    for _, path in ipairs(taken) do
      busy[path] = nil
    end
    cb(results)
  end
  ---Not before this call has returned, unless it is a blocking one.
  local function settle_soon(said)
    if opts.blocking then
      return settle(said)
    end
    vim.schedule(function()
      settle(said)
    end)
  end
  if #sent == 0 then
    return settle_soon({})
  end
  local ran, raised = pcall(program, sent, sent_letters, sent_held, opts, settle)
  if not ran then
    if answered then
      error(raised, 0) -- not the program's: whoever got the answer raised
    end
    settle_soon(vim.tbl_map(function()
      return { ok = false, err = tostring(raised) }
    end, sent))
  end
end

return M
