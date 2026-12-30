---@module 'lib.nvim.fs.find_upward_dir.matcher'
--- Marker-name matching shared by `find_upward_dir` and `find_root`.
---
--- Markers are plain basenames (`.git`, `package.json`) or shell-style globs
--- (`*.rockspec`, `*.cabal`). Globs are what `vim.fs.find`'s name-list form
--- cannot express — it compares names verbatim — so a marker set containing
--- one has to be turned into a predicate instead.
---
--- Only `*` and `?` are supported; that covers every root marker seen in the
--- wild and keeps the translation to a Lua pattern trivial and total.

local literal = require("lib.nvim.fs.literal")

local uv = vim.uv or vim.loop

local M = {}

local WINDOWS = package.config:sub(1, 1) == "\\"
-- read at call time, so that a spec can play the other system
M.WINDOWS = WINDOWS
-- what no directory entry has in its name
local NOT_IN_AN_ENTRY = WINDOWS and "[/\\%z]" or "[/%z]"

---`vim.fs.joinpath(dir, name)` for a folder of the walk. joinpath makes one slash of the two a UNC path starts
---with, which names another place: a folder on the current drive instead of one on the server.
---@param dir string
---@param name string
---@return string
function M.join(dir, name)
  return literal.keep_unc(vim.fs.joinpath(dir, name), dir, M.WINDOWS)
end

---Whether `dir` is the top of a share or of a device (`//server/share`, `//?/C:`): on Windows there is no folder
---above it, and `vim.fs.dirname` goes on to `//server` and then to the root of the current drive.
---@param dir string
---@return boolean
function M.is_share_root(dir)
  if not M.WINDOWS then
    return false
  end
  local path = dir:gsub("\\", "/")
  local device = path:match("^//[?.]/(.*)$")
  if not device then
    return path:find("^//[^/]+/[^/]+/?$") ~= nil
  end
  if device:find("^[Uu][Nn][Cc]/") then
    return device:find("^[^/]+/[^/]+/[^/]+/?$") ~= nil
  end
  return device:find("^[^/]+/?$") ~= nil
end

---The one spelling of the top of a share or a device; any other folder is returned as it is. Neovim 0.13 has a slash at
---the end of a share it comes to from below (`//server/share/`), older ones have none, and a walk that starts there has
---what the caller wrote. A share is spelled without, a drive or a volume (`//?/C:/`) with it: without, that is the
---device, which cannot be listed.
---@param dir string
---@return string
function M.top(dir)
  if not M.is_share_root(dir) then
    return dir
  end
  local path = dir:gsub("\\", "/"):gsub("/$", "")
  local device = path:find("^//[?.]/") and not path:find("^//[?.]/[Uu][Nn][Cc]/")
  return device and path .. "/" or path
end

---The folder above `dir`, or `dir` itself at the top.
---@param dir string
---@return string
function M.parent(dir)
  if M.is_share_root(dir) then
    return dir
  end
  return M.top(vim.fs.dirname(dir) or dir)
end

---True when any marker uses glob syntax.
---@param names string[]
---@return boolean
function M.has_glob(names)
  for _, name in ipairs(names) do
    if name:find("[%*%?]") then
      return true
    end
  end
  return false
end

---@internal
---Translate a single glob into an anchored Lua pattern.
---@param glob string
---@return string
local function to_pattern(glob)
  -- Escape every Lua-pattern magic character, then re-open the two wildcards.
  local escaped = glob:gsub("[%^%$%(%)%%%.%[%]%+%-%*%?]", "%%%0")
  escaped = escaped:gsub("%%%*", ".*"):gsub("%%%?", ".")
  return "^" .. escaped .. "$"
end

---Build a predicate matching any of `names`, glob-aware.
---
---The returned function has the signature `vim.fs.find` expects for its
---predicate form: `fun(name: string, path: string): boolean`.
---@param names string[]
---@return fun(name: string, path?: string): boolean
function M.build(names)
  local exact = {}
  local patterns = {}

  for _, name in ipairs(names) do
    if name:find("[%*%?]") then
      patterns[#patterns + 1] = to_pattern(name)
    else
      exact[name] = true
    end
  end

  return function(name)
    if exact[name] then
      return true
    end
    for _, pattern in ipairs(patterns) do
      if name:match(pattern) then
        return true
      end
    end
    return false
  end
end

-- ── Listings ──────────────────────────────────────────────────────────────────
--
-- A glob needs the entries of a folder, and a large one on a network path takes seconds to list. So
-- the listing runs on a worker thread and a walk waits for it only so long. A folder that has not
-- answered by then is unknown to this walk; its answer is kept for the ones after it.

---How long one walk waits for folder listings, all of them together.
M.BUDGET_MS = 200

---@internal
---How old a kept listing may be before it is asked for again.
local FRESH_NS = 30000 * 1e6

---@internal
---A listing that took less than this is not kept once a walk has seen everything.
local QUICK_NS = 50 * 1e6

---@internal
---How many listings may be under way at once. libuv has four worker threads for the whole editor; a
---network drive that is gone must not take them all.
local MAX_OPEN = 2

---@internal
---How many listings are kept. More than the folders of one search, so that it always gets on.
local MAX_KEPT = 64

---@class Lib.Fs.FindUpwardDir.Walk
---@field left integer                    Nanoseconds this walk may still wait.
---@field listed table<string, string[]>  The listings this walk has used.
---@field incomplete? boolean             A folder has not answered: the result is a guess, not to be cached or pinned.
---@field stale? boolean                  A listing older than 30 s was used, a new one is on its way: good to use, not to be cached.

---@class Lib.Fs.FindUpwardDir.Listing
---@field pending boolean
---@field outdated? boolean   `forget()` came while it was under way: its answer does not count.
---@field asked integer
---@field took? integer
---@field at? integer         When the last answer came.
---@field handle? uv.uv_fs_t  An answer whose entries have not been read yet.
---@field names? string[]     The last answer.

---@type table<string, Lib.Fs.FindUpwardDir.Listing>
local listings = {}

---How many of them are under way.
local open = 0

---A new walk, with the whole budget.
---@return Lib.Fs.FindUpwardDir.Walk
function M.walk()
  return { left = M.BUDGET_MS * 1e6, listed = {} }
end

---Drop what is kept of slow folders. A listing under way may have passed the entry that is new by now,
---so its answer will not be used either; the folder is listed again once it has come, not beside it.
function M.forget()
  for dir, listing in pairs(listings) do
    if listing.pending then
      listing.names = nil
      listing.outdated = true
    else
      listings[dir] = nil
    end
  end
end

---To be called when a walk is over. Once it has seen every folder, only the slow listings are kept.
---@param walk Lib.Fs.FindUpwardDir.Walk
function M.finish(walk)
  if walk.incomplete then
    return -- the next walk goes on from here: its budget is for the folders this one did not see
  end
  for dir in pairs(walk.listed) do
    local listing = listings[dir]
    if listing and not listing.pending and listing.took < QUICK_NS then
      listings[dir] = nil
    end
  end
end

---@internal
---@param handle uv.uv_fs_t?  nil for a directory that cannot be read
---@return string[]
local function read(handle)
  local names = {}
  while handle do
    local name = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    names[#names + 1] = name
  end
  return names
end

---@internal
---Start listing `dir`; `listing` has the answer once it is no longer pending.
---@param dir string
---@param listing Lib.Fs.FindUpwardDir.Listing
local function ask(dir, listing)
  open = open + 1
  listing.pending = true
  listing.asked = uv.hrtime()
  local function answer(handle)
    open = open - 1
    listing.handle = handle
    listing.names = not handle and {} or nil
    listing.at = uv.hrtime()
    listing.took = listing.at - listing.asked
    listing.pending = false
  end
  local taken = uv.fs_scandir(dir, function(_, handle)
    answer(handle)
  end)
  -- A request libuv refuses never calls back (on Windows: a name that is not valid UTF-8).
  if not taken then
    answer(nil)
  end
end

---@internal
---Make room for one more listing: the one answered longest ago goes.
local function trim()
  local count, oldest = 0, nil
  for dir, listing in pairs(listings) do
    count = count + 1
    if not listing.pending and (not oldest or listing.at < listings[oldest].at) then
      oldest = dir
    end
  end
  if count >= MAX_KEPT and oldest then
    listings[oldest] = nil
  end
end

---@internal
---`dir` as an absolute path: the listing of a relative one is wrong after the next `:cd`.
---@param dir string
---@return string
local function absolute(dir)
  if dir:find("^[/\\]") or dir:find("^%a:") then
    return dir
  end
  local cwd = uv.cwd()
  return cwd and vim.fs.joinpath(cwd, dir) or dir
end

---@internal
---The entries of `dir`, none for one that cannot be read; nil when it has not answered yet.
---@param dir string
---@param walk Lib.Fs.FindUpwardDir.Walk
---@return string[]?
local function list(dir, walk)
  dir = absolute(dir)
  if walk.listed[dir] then
    return walk.listed[dir]
  end
  if vim.in_fast_event() then
    return read(uv.fs_scandir(dir)) -- vim.wait() is not allowed here
  end

  local listing = listings[dir]
  if listing and listing.outdated and not listing.pending then
    listing = nil
  end
  if not listing then
    if walk.left <= 0 or open >= MAX_OPEN then
      return nil
    end
    trim()
    listing = { pending = true, asked = 0 }
    listings[dir] = listing
    ask(dir, listing)
    -- `fast_only`: nothing that was scheduled runs in the middle of the caller.
    vim.wait(math.ceil(walk.left / 1e6), function()
      return not listing.pending
    end, 1, true)
    -- Still pending: the budget is spent, or Ctrl-C ended the wait. Later walks do not wait for it.
    walk.left = listing.pending and 0 or walk.left - listing.took
  end

  if listing.handle then
    listing.names, listing.handle = read(listing.handle), nil
  end
  local names = listing.names
  local old = listing.pending or uv.hrtime() - listing.at > FRESH_NS
  if old and not listing.pending and open < MAX_OPEN then
    ask(dir, listing)
    listing.names = listing.names or names -- the old entries serve until the new ones are there
  end
  if names and old then
    walk.stale = true
  end
  walk.listed[dir] = names
  return names
end

---@internal
---Whether `dir` holds one of the markers that are plain names.
---@param names string[]
---@param dir string
---@return boolean
local function holds_exact(names, dir)
  for _, name in ipairs(names) do
    if not name:find("[%*%?]") and uv.fs_stat(M.join(dir, name)) then
      return true
    end
  end
  return false
end

---@internal
---Whether `dir` holds one of `names`, all plain, as its listing would tell: each name is asked for, so the
---cost does not grow with the folder, and the folder is listed only where the query cannot tell.
---Upper and lower case count as the file system says.
---@param matches fun(name: string): boolean Built from `names`.
---@param names string[]
---@param dir string
---@param walk? Lib.Fs.FindUpwardDir.Walk
---@return boolean
local function holds_entry(matches, names, dir, walk)
  for _, name in ipairs(names) do
    -- a listing returns entries only: never ".", ".." or a path
    if name ~= "" and name ~= "." and name ~= ".." and not name:find(NOT_IN_AN_ENTRY) then
      -- `lstat`, not `stat`: a listing names a link whether or not its target exists
      local found, _, code = uv.fs_lstat(M.join(dir, name))
      if found and uv.fs_access(dir, "R") then
        return true
      end
      -- a folder that cannot be read lists nothing; one that cannot be entered answers no query
      if found or (code ~= "ENOENT" and code ~= "ENOTDIR") then
        return M.holds(matches, dir, walk)
      end
    end
  end
  return false
end

---Whether `dir` directly holds an entry `matches` accepts. False for a directory that cannot be read,
---and for one that has not been listed in time: then `walk.incomplete` is set.
---@param matches fun(name: string): boolean
---@param dir string
---@param walk? Lib.Fs.FindUpwardDir.Walk  Shared by the folders of one search; default a new one
---@param names? string[]  What `matches` was built from: the plain names among them need no listing
---@return boolean
function M.holds(matches, dir, walk, names)
  if names and not M.has_glob(names) then
    return holds_entry(matches, names, dir, walk)
  end
  walk = walk or M.walk()
  local entries = list(dir, walk)
  if not entries then
    if names and holds_exact(names, dir) then
      return true
    end
    walk.incomplete = true
    return false
  end
  for _, name in ipairs(entries) do
    if matches(name) then
      return true
    end
  end
  return false
end

return M
