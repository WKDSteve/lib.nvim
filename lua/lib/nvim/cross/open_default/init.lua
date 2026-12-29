---@module 'lib.nvim.cross.open_default'
--- Open a path or URL with the system's default application — the
--- cross-platform equivalent of double-clicking it in a file manager
--- (extension/URL-scheme decides the app: PDF → PDF viewer, .docx → Word,
--- https:// → default browser).
---
--- Platform dispatch:
---   Windows → rundll32 url.dll,FileProtocolHandler <url>, the same with an
---             absolute backslashed path; on the workstation
---             (`NVIM_MACHINE_ROLE`) explorer.exe <path>. See windows.lua.
---   WSL     → converts path to a Windows path via `wslpath`, then same as
---             Windows; a URL skips straight to rundll32 (no path to
---             convert); falls back to `xdg-open` for a Linux-side file with
---             no Windows-side equivalent.
---   macOS   → open <target>
---   Linux   → xdg-open <target>
---
--- Upstreamed from open.nvim's `handlers/default.lua` (the most complete of
--- three independent copies found across the author's plugins —
--- markdown.nvim's own version, for one, has no WSL handling at all). Spawns
--- detached via `lib.nvim.cross.run.run_detached`, matching how that helper
--- was itself upstreamed from open.nvim previously.

local run = require("lib.nvim.cross.run")
local expand_path = require("lib.nvim.cross.fs.expand_path")
local windows = require("lib.nvim.cross.open_default.windows")

---@internal
---@param text string
---@return boolean
local function looks_like_url(text)
  -- Any URI scheme (`ssh:`, `mailto:`, `file:`, `magnet:`); at least two characters, so a
  -- drive letter (`C:\x`) stays a path.
  return text:match("^%a[%w+.-]+:") ~= nil or text:match("^www%.") ~= nil
end

--- Whether `opts.schemes` lets `target` through. Only a URL is judged: a path has no scheme. A
--- value that is not a list of strings fails closed, because the caller asked for a limit and a
--- typo must not turn it into no limit at all.
---@internal
---@param target string
---@param schemes string[]
---@return boolean ok
---@return string|nil err
local function scheme_allowed(target, schemes)
  if type(schemes) ~= "table" or not vim.islist(schemes) then
    return false, "opts.schemes must be a list of strings"
  end
  local wanted = {}
  for _, name in ipairs(schemes) do
    if type(name) ~= "string" then
      return false, "opts.schemes must be a list of strings"
    end
    wanted[name:lower()] = true
  end
  if not looks_like_url(target) then
    return true
  end
  -- A bare `www.` target has no scheme of its own; the browser reads it as https.
  local scheme = (target:match("^(%a[%w+.-]+):") or "https"):lower()
  if wanted[scheme] then
    return true
  end
  return false, "URI scheme not allowed: " .. scheme
end

---@internal
---@param unix_path string
---@return string|nil
local function wsl_to_win_path(unix_path)
  return require("lib.nvim.cross.fs.wslpath").to_win(unix_path)
end

--- Whether a target that `looks_like_url` leaves to the paths names another computer all the same: a
--- share, or an address with something in front of it (`<https://…`). `//x/y` is a share on Windows and
--- an ordinary path elsewhere.
---@internal
---@param target string
---@param on_windows boolean
---@return boolean
local function names_a_host(target, on_windows)
  -- two characters at least, as in `looks_like_url`: `C://x` is a path
  return target:find("%a[%w+.-]+://") ~= nil
    or target:find(on_windows and "^[/\\][/\\]" or "^\\\\") ~= nil
end

--- The path `target` names. A file that exists under exactly this name keeps it: `$` and `%` are
--- ordinary characters in a file name (`notes/$HOME.md`), so only a leading `~` is resolved for it.
--- Anything else gets its variables expanded (`$HOME/notes.md`), except behind the name of another
--- computer: there the value of a variable would be sent to it.
---@internal
---@param target string
---@param on_windows boolean
---@return string
local function local_path(target, on_windows)
  local named = target
  if target == "~" or target:match(vim.fn.has("win32") == 1 and "^~[/\\]" or "^~/") then
    named = ((vim.uv or vim.loop).os_homedir() or "~") .. target:sub(2)
  end
  if names_a_host(target, on_windows) or (vim.uv or vim.loop).fs_lstat(named) then
    return named
  end
  return expand_path(target)
end

---What the POSIX openers and `wslpath` get: a URL untouched, a path by `local_path`. A path that starts
---with a dash gets "./" in front, or they would read it as one of their options.
---@internal
---@param target string
---@return string
local function local_target(target)
  if looks_like_url(target) then
    return target
  end
  local path = local_path(target, false)
  return path:sub(1, 1) == "-" and "./" .. path or path
end

--- A path as Windows resolves it for an opener: absolute, and spelled with
--- backslashes. `local_path` leaves a relative path relative (`./clip.mp4`), and
--- an opener does not run in the folder it is relative to.
---
--- URLs are handed over untouched: `:p` on `https://example.com/x` would
--- prefix the working directory and destroy it.
---@param target string
---@return string
local function windows_target(target)
  if looks_like_url(target) then
    return target
  end
  local path = local_path(target, true)
  if path:find("^~[^/\\]") then
    -- a name (`~$doc.docx`), in which `:p` would expand the variables
    local literal = require("lib.nvim.fs.literal")
    path = literal.normalize(literal.absolute(path))
  end
  -- `:p` also collapses `.` and `..`.
  local absolute = vim.fn.fnamemodify(path, ":p")
  if absolute == "" then
    absolute = path
  end
  return (absolute:gsub("/", "\\"))
end

---Open `target` (a filesystem path or URL) with the system default handler.
---
---`opts.on_exit`, when given, runs the opener **attached** (via `jobstart`)
---and reports its exit code — the opposite of the default fire-and-forget
---`run_detached` path, whose `ok` return says only that a command was
---dispatched. Absorbed from this repo's former, less complete URL-opener
---module (removed 2026-09-06 once every caller migrated to this function).
---
---`opts.schemes`, when given, is the list of URI schemes this call may open (any case; a bare
---`www.` target counts as `https`). Pass it when `target` comes from untrusted text such as a
---Markdown link: without it every scheme reaches the registered handler, on Windows also
---`ms-msdt:` or `search-ms:`. Paths are not affected.
---
---`opts.literal` is for the real name of a file (a buffer name, a directory entry): never a URL, and
---`$NAME` in it is no variable; only a leading "~/" is resolved. A missing file is an error.
---@param target string
---@param opts? { on_exit?: fun(code: integer), schemes?: string[], literal?: boolean }
---@return boolean ok
---@return string|nil err
return function(target, opts)
  if type(target) ~= "string" or target == "" then
    return false, "empty target"
  end

  opts = opts or {}

  if opts.literal then
    -- absolute, so nothing below takes the name for a URL
    local literal = require("lib.nvim.fs.literal")
    target = literal.normalize(literal.absolute(target))
    -- a name that is gone would have its variables expanded and open another file
    if not (vim.uv or vim.loop).fs_lstat(target) then
      return false, "no such file or directory: " .. target
    end
  end

  if opts.schemes ~= nil then
    local allowed, why = scheme_allowed(target, opts.schemes)
    if not allowed then
      return false, why
    end
  end

  local is_windows = require("lib.nvim.cross.platform.is_windows")()
  local is_wsl = require("lib.nvim.cross.platform.is_wsl")()
  local is_macos = require("lib.nvim.cross.platform.is_macos")()

  local cmd, err, verbatim

  if is_windows and not is_wsl then
    cmd, err, verbatim = windows.argv(windows_target(target), not looks_like_url(target), false)
  elseif is_wsl then
    if looks_like_url(target) then
      cmd, err = windows.argv(target, false, true)
    else
      local win_path = wsl_to_win_path(local_target(target))
      if win_path then
        cmd, err = windows.argv(win_path, true, true)
      elseif vim.fn.executable("xdg-open") == 1 then
        cmd = { "xdg-open", local_target(target) }
      else
        return false, "cannot determine how to open: " .. target
      end
    end
  elseif is_macos then
    cmd = { "open", local_target(target) }
  else
    if vim.fn.executable("xdg-open") ~= 1 then
      return false, "xdg-open not found — install xdg-utils"
    end
    cmd = { "xdg-open", local_target(target) }
  end

  if not cmd then
    return false, err
  end

  if verbatim then
    return windows.start(cmd, opts.on_exit)
  end

  if opts.on_exit then
    local jid = require("lib.nvim.cross.executable.start").jobstart(
      require("lib.nvim.cross.executable").argv(cmd),
      {
        on_exit = function(_, code)
          opts.on_exit(code)
        end,
      }
    )
    if jid <= 0 then
      return false, "jobstart failed"
    end
    return true
  end

  return run.run_detached(cmd)
end
