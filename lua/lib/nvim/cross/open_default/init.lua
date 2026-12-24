---@module 'lib.nvim.cross.open_default'
--- Open a path or URL with the system's default application — the
--- cross-platform equivalent of double-clicking it in a file manager
--- (extension/URL-scheme decides the app: PDF → PDF viewer, .docx → Word,
--- https:// → default browser).
---
--- Platform dispatch:
---   Windows → URL: rundll32 url.dll,FileProtocolHandler <url>
---             path: the same, with the absolute backslashed path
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

--- The path `target` names. A file that exists under exactly this name keeps it: `$` and `%` are
--- ordinary characters in a file name (`notes/$HOME.md`), so only a leading `~` is resolved for it.
--- Anything else gets its variables expanded (`$HOME/notes.md`).
---@internal
---@param target string
---@return string
local function local_path(target)
  local named = target
  if target == "~" or target:match(vim.fn.has("win32") == 1 and "^~[/\\]" or "^~/") then
    named = ((vim.uv or vim.loop).os_homedir() or "~") .. target:sub(2)
  end
  if (vim.uv or vim.loop).fs_lstat(named) then
    return named
  end
  return expand_path(target)
end

---What the POSIX openers get: a URL untouched, a path by `local_path`.
---@internal
---@param target string
---@return string
local function local_target(target)
  return looks_like_url(target) and target or local_path(target)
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
  local path = local_path(target)
  -- `:p` also collapses `.` and `..`.
  local absolute = vim.fn.fnamemodify(path, ":p")
  if absolute == "" then
    absolute = path
  end
  return (absolute:gsub("/", "\\"))
end

--- The argv that opens `target` (a URL, or an absolute backslashed path) on Windows:
--- `FileProtocolHandler` hands it to ShellExecute. rundll32 reads the rest of its command line as
--- the target, where a double quote does not survive: in a URL it goes as `%22`, a path cannot have
--- one. A control character is refused.
---
--- A path does not go to `explorer.exe` either: that splits its argument at commas and opens the
--- wrong thing for `a, b.pdf`.
---@internal
---@param target string
---@return string[]|nil argv
---@return string|nil err
local function windows_argv(target)
  if target:find("%c") then
    return nil, "the target contains a control character"
  end
  if looks_like_url(target) then
    target = target:gsub('"', "%%22")
  elseif target:find('"', 1, true) then
    return nil, "the path contains a double quote"
  else
    -- `C:\a b\` would be quoted as `"C:\a b\\"`; a drive root keeps its separator
    target = target:gsub("([^:\\])\\+$", "%1")
  end
  return { "rundll32.exe", "url.dll,FileProtocolHandler", target }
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

  local cmd, err

  if is_windows and not is_wsl then
    -- ShellExecute in-process: `?`, `&`, `%xx` and long URLs arrive intact and the exit
    -- code is reliable. Not `cmd.exe /C start` (its tokenizer cuts a bare `&`: any link
    -- with 2+ query params) and not `explorer.exe`: that is a folder browser which, given
    -- a URL with `?`, `&` or a `%xx` escape, takes the argument for a path pattern, drops
    -- it and opens the Documents folder instead -- in a hidden window, since children
    -- start hidden -- while exiting 1 exactly as on success. Measured 2026-10-14 against
    -- Chrome: `https://x/plain` opened, `https://x/?q=1` and `https://x/a&b=1` did not.
    cmd, err = windows_argv(windows_target(target))
  elseif is_wsl then
    if looks_like_url(target) then
      cmd, err = windows_argv(target)
    else
      local win_path = wsl_to_win_path(local_target(target))
      if win_path then
        cmd, err = windows_argv(win_path)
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

  if opts.on_exit then
    local jid = vim.fn.jobstart(cmd, {
      on_exit = function(_, code)
        opts.on_exit(code)
      end,
    })
    if jid <= 0 then
      return false, "jobstart failed"
    end
    return true
  end

  return run.run_detached(cmd)
end
