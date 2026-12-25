---@module 'lib.nvim.cross.fs.separators.collapse_dots'
--- Lexically collapse '.'/'..' segments and repeated separators in a path.
--- Pure string transform: no `~`/env expansion, no disk access, no symlink
--- resolution. Complements the sibling separator helpers:
---   * unify_slashes -> '\' to '/'            (pure, direction fixed)
---   * normalize     -> to the OS-native sep  (pure, direction per-OS)
---   * collapse_dots -> simplify segments     (pure, segment-level)
--- Works in forward-slash space (unifies the input first) and returns
--- forward-slash form. Keeps a leading '/' (POSIX root) and a 'C:' drive
--- prefix intact, and never pops past either of them.
---
--- On Windows a path that starts with two slashes is on a share: '//server/share'
--- stays as it is, and '..' ends there, as it does for the system. The same goes
--- for a device path ('//?/C:', '//?/UNC/server/share'). On every other system
--- '//x' is an ordinary path and becomes '/x'.
---
--- The public return function is a thin orchestrator: it only wires together
--- the small, independently-testable pure helpers below. Each step (validate,
--- unify, detect root, split, collapse, join) can be modified or debugged in
--- isolation without touching the others.

local unify_slashes = require("lib.nvim.cross.fs.separators.unify_slashes")

---@internal
--- Guard: the input must be a string. Returns it unchanged for chaining.
---@param path string
---@return string
local function validate(path)
  assert(
    type(path) == "string",
    "[lib.nvim.cross.fs.separators.collapse_dots] parameter 'path' must be type of string, but is "
      .. type(path)
  )
  return path
end

---@internal
--- Detect the root prefix: '//' for a share on Windows, '/' for any other
--- absolute path, '' otherwise. Nothing but slashes names no server.
---@param path string  # forward-slash form
---@param win boolean|nil  # nil: the system Neovim runs on
---@return string root  # "//", "/" or ""
local function detect_root(path, win)
  if path:find("^//+[^/]") then
    if win == nil then
      win = require("lib.nvim.cross.platform.is_windows")()
    end
    if win then
      return "//"
    end
  end
  return path:match("^/") and "/" or ""
end

---@internal
--- How many segments behind '//' belong to the root: the server and the share, or
--- what a device path has in their place.
---@param segments string[]
---@return integer
local function share_len(segments)
  if segments[1] ~= "?" and segments[1] ~= "." then
    return 2
  end
  return (segments[2] or ""):lower() == "unc" and 4 or 2
end

---@internal
--- Split a forward-slash path into its non-empty segments (drops repeated '/').
---@param path string  # forward-slash form
---@return string[] segments
local function split_segments(path)
  local segments = {}
  for seg in path:gmatch("[^/]+") do
    segments[#segments + 1] = seg
  end
  return segments
end

---@internal
--- True when a segment is a bare Windows drive prefix ('C:', 'e:').
---@param seg string
---@return boolean
local function is_drive_prefix(seg)
  return seg:match("^%a:$") ~= nil
end

---@internal
--- Reduce raw segments into a collapsed stack, applying the '.'/'..' rules.
--- Pure: builds and returns a fresh list, never mutates the input.
---@param segments string[]
---@param has_root boolean  # true when the path started at a root ('/' or '//')
---@param pinned integer  # so many segments are never popped (`share_len`)
---@return string[] collapsed
local function collapse_segments(segments, has_root, pinned)
  local out = {}
  for i, seg in ipairs(segments) do
    if seg == "." and i == 1 and pinned > 0 then
      out[1] = seg -- the device path '//./...'
    elseif seg == "." then
      -- current dir: drop
    elseif seg == ".." then
      local top = out[#out]
      if top and is_drive_prefix(top) then
        -- at a Windows drive root ('C:'): '..' is a no-op, drop it
      elseif pinned > 0 and #out <= pinned then
        -- at the share: '..' is a no-op, drop it
      elseif #out > 0 and top ~= ".." then
        table.remove(out)
      elseif not has_root then
        -- relative path climbing above its base: keep the '..'
        out[#out + 1] = seg
      end
      -- POSIX absolute at root: a '..' is a no-op (drop it)
    else
      out[#out + 1] = seg
    end
  end
  return out
end

---@internal
--- Reassemble a root marker and collapsed segments into a path string.
---@param root string  # "//", "/" or ""
---@param segments string[]
---@return string
local function join(root, segments)
  return root .. table.concat(segments, "/")
end

---@param path string
---@param opts? { win?: boolean }  # read the path as Windows does, or not; default: the system Neovim runs on
---@return string
return function(path, opts)
  local unified = unify_slashes(validate(path))
  -- a table, not just truthy: `f(s:gsub(...))` passes the count here
  local win = nil
  if type(opts) == "table" then
    win = opts.win
  end
  local root = detect_root(unified, win)
  local raw = split_segments(unified)
  local kept = collapse_segments(raw, root ~= "", root == "//" and share_len(raw) or 0)
  return join(root, kept)
end
