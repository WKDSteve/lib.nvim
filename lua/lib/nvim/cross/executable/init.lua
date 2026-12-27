---@module 'lib.nvim.cross.executable'
--- Executable lookup helpers: PATH resolution and Mason-managed binaries.
---
--- Consolidates a pattern independently re-implemented in several plugins
--- (open.nvim's `util.find_exec`, dap.nvim's `utils.executable`): "is this
--- on PATH", "which of these candidates is", and "resolve a Mason-installed
--- binary's path, accounting for the .cmd suffix Mason uses on Windows".
---
--- Lookups are **memoized per name**. `vim.fn.executable()` / `vim.fn.exepath()`
--- walk every entry of $PATH and stat candidate filenames; on Windows each of
--- those stats also passes the AV filter driver, which makes a single call cost
--- milliseconds rather than microseconds. Config that asks "is this tool
--- available?" for a dozen language servers at startup pays that repeatedly and
--- synchronously on the main loop — measurably: ~13 ms of unattributed time per
--- cluster of checks in a `nvim --startuptime` log.
---
--- The trade-off: a tool installed (or removed) *during* a session is not
--- noticed until the cache is dropped. Call `clear()` after installing
--- something, or `clear(name)` for a single entry. Anything checking for a tool
--- it just installed itself should clear that name.
---
--- Memoizing does not help the FIRST lookup of each name, and a name that is
--- not installed is the expensive one (every $PATH entry x every $PATHEXT
--- extension, ~40 ms measured). On native Windows the time spent in native
--- lookups is therefore added up, and once it reaches what an index of $PATH
--- costs to build (`executable.index`, ~30-65 ms) the index is built right
--- there, synchronously: from then on every not-yet-seen name is answered from
--- a table. Synchronously, because the typical caller is a loop over a dozen
--- names (dap adapters, language servers) that never yields to the event loop --
--- a background build could not finish inside it. Never spending more on native
--- lookups than the index costs is the point; `warm()` builds it ahead of time.
--- The index expires (see `index.MAX_AGE_MS`) and is dropped when $PATH changes;
--- whatever it cannot answer goes to `vim.fn` as before.

local index = require("lib.nvim.cross.executable.index")

local M = {}

--- Milliseconds of native lookups after which the index is cheaper: about what
--- building it costs (30-65 ms measured), so the total is never more than twice
--- what the cheapest strategy in hindsight would have paid.
local INDEX_BREAKEVEN_MS = 60

---@type number  ms spent in native lookups so far
local native_ms = 0

---@type table<string, boolean>  names that must skip the index (cleared by name)
local bypass = {}

---Account for one native lookup that took `ms`; on Windows, build the index
---once the native lookups have cost as much as it would.
---@param ms number
---@return nil
local function note_native(ms)
  native_ms = native_ms + ms
  if native_ms >= INDEX_BREAKEVEN_MS and index.supported() and not index.ready() then
    index.build()
  end
end

---@return number ms
local function now_ms()
  return (vim.uv or vim.loop).hrtime() / 1e6
end

---Ask the index for `name`, unless the caller cleared that name (a tool
---installed a moment ago is not in an index built before it). The entry stays
---until a full `clear()`: `exists` and `path` both look the name up once.
---@param name string
---@return string|nil path
---@return boolean known
local function from_index(name)
  if bypass[name] then
    return nil, false
  end
  return index.lookup(name)
end

---@type table<string, boolean>
local exists_cache = {}

---@type table<string, string|false>  false = "looked up, not found"
local path_cache = {}

-- ------------------------------------------------- programs as they may be started

-- Windows, and Neovim's lookup with it (`exepath`, `jobstart`, `vim.system`), looks for a bare program name in the
-- current folder before $PATH: a cloned project could bring its own `git.exe` or `pwsh.bat` and have it started.

local uv = vim.uv or vim.loop

--- Of the machine, not of `cross.platform`: it decides what a real spawn does.
local REAL_WINDOWS = (uv.os_uname().sysname or ""):find("Windows", 1, true) ~= nil

local DEFAULT_PATHEXT = ".COM;.EXE;.BAT;.CMD"

--- How long "not found" is believed for the same $PATH: a tool installed during the session shows up after it.
local MISS_AGE_MS = 5000

---@type table<string, { key: string, path: string|nil, at: number }>
local program_cache = {}

---@param name any
---@return boolean bare  a name the system would search for
local function searched(name)
  return REAL_WINDOWS
    and type(name) == "string"
    and name ~= ""
    and not name:find("[/\\]")
    and require("lib.nvim.cross.platform.is_windows")()
end

---The $PATH an environment for a child names.
---@param env table|nil  `name -> value` (vim.system) or a list of "NAME=value" (uv.spawn)
---@return string|nil
local function path_of(env)
  if type(env) ~= "table" then
    return nil
  end
  for k, v in pairs(env) do
    if type(v) == "string" then
      if type(k) == "string" and k:upper() == "PATH" then
        return v
      end
      local value = type(k) == "number" and v:match("^[Pp][Aa][Tt][Hh]=(.*)$")
      if value then
        return value
      end
    end
  end
  return nil
end

---The first of `files` in the absolute folders of `path`. A relative entry (`.`, `bin`) names the current folder or
---one below it and is left out.
---@param path string
---@param files string[]
---@param stat fun(file: string): table|nil
---@return string|nil
local function search(path, files, stat)
  for entry in path:gmatch("[^;]+") do
    local dir = entry:gsub('"', "")
    if dir:find("^%a:[/\\]") or dir:find("^[/\\][/\\]") then
      dir = dir:gsub("[/\\]+$", "") .. "\\"
      for _, file in ipairs(files) do
        local found = stat(dir .. file)
        if found and found.type ~= "directory" then
          return dir .. file
        end
      end
    end
  end
  return nil
end

---`name` as it may be started. On Windows a bare name is answered with the full path of the program on $PATH, never
---with a file of the current folder, and with nil when there is none. A name with a separator, and every name on
---another system, is returned as it is. Safe in a fast event.
---
---The answer is that of Neovim's `jobstart` / `vim.system` (every $PATHEXT extension, then what libuv finds), with
---`opts.uv` that of `uv.spawn` (`.com` and `.exe` only, on the $PATH of `opts.env` when it names one). Cached per name
---and $PATH.
---@param name string
---@param opts? Lib.Cross.Executable.ProgramOpts
---@return string|nil
function M.program(name, opts)
  if not searched(name) then
    return name
  end
  opts = opts or {}
  local own = uv.os_getenv("PATH") or ""
  local child = path_of(opts.env)
  local pathext = uv.os_getenv("PATHEXT") or DEFAULT_PATHEXT
  local id = (opts.uv and "uv:" or "vim:") .. name
  local key = own .. "\0\0" .. tostring(child) .. "\0\0" .. pathext
  local now = uv.hrtime() / 1e6
  local hit = program_cache[id]
  if hit and hit.key == key then
    if hit.path then
      if uv.fs_lstat(hit.path) then
        return hit.path
      end
    elseif now - hit.at < MISS_AGE_MS then
      return nil
    end
  end

  local ext = name:match("%.[^%.]*$")
  ext = ext and ext:lower()
  local libuv = { name .. ".com", name .. ".exe" }
  if ext then
    table.insert(libuv, 1, name)
  end

  local found
  if not opts.uv then
    local files, listed = {}, false
    for e in pathext:lower():gmatch("[^;]+") do
      files[#files + 1] = name .. e
      listed = listed or e == ext
    end
    if listed then
      table.insert(files, 1, name)
    end
    found = search(own, files, uv.fs_stat)
  end
  -- lstat, as libuv reads it: the app execution aliases (`wt.exe`) are links that stat cannot follow
  found = found or search(child or own, libuv, uv.fs_lstat)
  program_cache[id] = { key = key, path = found, at = now }
  return found
end

---`M.program`, and for a name it does not find a path that can never exist (`<` is not allowed in a file name), so
---that the start fails as that of a missing program does, at every kind of call.
---@param name string
---@param opts? Lib.Cross.Executable.ProgramOpts
---@return string
function M.argv0(name, opts)
  return M.program(name, opts)
    or ((uv.os_getenv("SystemDrive") or "C:") .. "\\<not on PATH>\\" .. name)
end

---`argv` with its program replaced by `M.argv0`, for the call that starts it. `argv` itself is not changed; anything
---that is no argv (a command string) is returned as it is.
---@generic T
---@param argv T
---@param opts? Lib.Cross.Executable.ProgramOpts
---@return T
function M.argv(argv, opts)
  if type(argv) ~= "table" or type(argv[1]) ~= "string" then
    return argv
  end
  local first = M.argv0(argv[1], opts)
  if first == argv[1] then
    return argv
  end
  local out = {}
  for k, v in pairs(argv) do
    out[k] = v
  end
  out[1] = first
  return out
end

---Whether the current folder holds a file Vim's lookup could take for `name`.
---@param name string
---@return boolean
local function planted(name)
  local cwd = uv.cwd()
  if not cwd then
    return false
  end
  local base = cwd:gsub("[/\\]+$", "") .. "\\" .. name
  local function file(path)
    local stat = uv.fs_lstat(path)
    return stat ~= nil and stat.type ~= "directory"
  end
  if file(base) then
    return true
  end
  for ext in (uv.os_getenv("PATHEXT") or DEFAULT_PATHEXT):gmatch("[^;]+") do
    if file(base .. ext) then
      return true
    end
  end
  return false
end

---`vim.fn.executable(name) == 1`, but on Windows a file of the current folder alone does not count. Not memoized.
---@param name string
---@return boolean
function M.installed(name)
  if vim.fn.executable(name) ~= 1 then
    return false
  end
  return not (searched(name) and planted(name)) or M.program(name) ~= nil
end

-- ------------------------------------------------------------------ lookups

---Drop memoized lookups so the next call re-checks $PATH.
---Pass `name` to invalidate a single entry, or nothing to clear everything.
---@param name? string
---@return nil
function M.clear(name)
  if name == nil then
    exists_cache = {}
    path_cache = {}
    bypass = {}
    native_ms = 0
    program_cache = {}
    index.reset()
    return
  end
  program_cache["vim:" .. name], program_cache["uv:" .. name] = nil, nil
  exists_cache[name] = nil
  path_cache[name] = nil
  bypass[name] = true
end

---Build the $PATH index in the background now (native Windows only; a no-op
---elsewhere). For a caller that knows it is about to ask for many names, e.g.
---a health check listing every configured tool.
---@return nil
function M.warm()
  index.build_async()
end

---True when `name` is found on PATH. Memoized; see `clear()`.
---@param name string
---@return boolean
function M.exists(name)
  local hit = exists_cache[name]
  if hit ~= nil then
    return hit
  end
  local resolved, known = from_index(name)
  local found
  if known then
    found = resolved ~= nil
  else
    local t0 = now_ms()
    found = vim.fn.executable(name) == 1 or index.alias(name) ~= nil
    note_native(now_ms() - t0)
    -- not a file of the current folder
    if found and searched(name) and planted(name) then
      found = M.program(name) ~= nil
    end
  end
  exists_cache[name] = found
  return found
end

---Absolute path to `name` if it is on PATH, else nil. Memoized; see `clear()`.
---@param name string
---@return string|nil
function M.path(name)
  local hit = path_cache[name]
  if hit ~= nil then
    -- `false` is the cached "not on PATH" sentinel.
    return hit or nil
  end
  local resolved, known = from_index(name)
  if not known then
    local t0 = now_ms()
    local exe = vim.fn.exepath(name)
    resolved = (exe ~= "" and exe) or index.alias(name)
    note_native(now_ms() - t0)
    -- not a file of the current folder
    if resolved and searched(name) and planted(name) then
      resolved = M.program(name)
    end
  end
  path_cache[name] = resolved or false
  return resolved
end

---Return the first executable found on PATH from a single name or a list
---of candidate names, or nil if none are found.
---@param name_or_candidates string|string[]
---@return string|nil
function M.find(name_or_candidates)
  if type(name_or_candidates) == "string" then
    return M.exists(name_or_candidates) and name_or_candidates or nil
  end
  for _, name in ipairs(name_or_candidates) do
    if M.exists(name) then
      return name
    end
  end
  return nil
end

---Resolve a Mason-managed binary's path (`stdpath("data")/mason/bin/<name>`,
---with a `.cmd` suffix on native Windows), or nil if it isn't installed.
---Deliberately NOT memoized: this is a direct `fs_stat` of one known path (no
---$PATH walk), and Mason installs binaries mid-session, which is exactly the
---case a cache would get wrong.
---@param package_name string
---@return string|nil
function M.mason_bin(package_name)
  local bin = vim.fn.stdpath("data") .. "/mason/bin/" .. package_name
  if require("lib.nvim.cross.platform.is_windows")() then
    bin = bin .. ".cmd"
  end

  local ok, stat = pcall(uv.fs_stat, bin)
  if ok and stat then
    return bin
  end
  return nil
end

---@type Lib.Cross.Executable
return M
