---@module 'lib.nvim.fs.open.url.system_opener'
--- Open a path/URL with the OS default handler — the shared per-OS dispatch
--- every plugin that shells out to `open`/`xdg-open`/`start` was reimplementing
--- independently (see the `lib_NEW_MODULES.md`/`replace_moduls.md` survey).
---
--- Dispatch order:
---   1. Windows and WSL: `lib.nvim.cross.open_default` (rundll32, a
---      fixed argument list).
---      Not `vim.ui.open`: its default there is `cmd.exe /c start`, or on WSL
---      `wslview` (PowerShell), and both read the target as command text.
---   2. Elsewhere `vim.ui.open` (Neovim 0.10+) unless `cfg.prefer_ui_open ==
---      false` or `cfg.on_exit` was passed. This is the shell-independent,
---      upstream-maintained path and should win whenever it exists. One case
---      goes to 3: a target with the `$NAME` of a variable that is set, which
---      Neovim's own `vim.ui.open` would replace by the value. An override of
---      the user gets that one, too.
---   3. A per-OS **argv list** — never a shell string. The list form matters:
---      the string form goes through `&shell` + `shellescape`, which quotes
---      paths containing spaces incorrectly under `shell=pwsh` on Windows.
---
--- Only `http`, `https`, `mailto` and `file` addresses are opened, and paths;
--- any other scheme is refused with a message as the second return value.
---
--- `cfg` is entirely optional. Windows support is enabled by default; pass
--- `cfg.enable_windows_opener = false` to opt back out.
--- `cfg.open_cmd_mac`/`open_cmd_unix`/`open_cmd_wsl` override the respective
--- command.

require("lib.nvim.fs.open.url.system_opener.@types")

local names = require("lib.nvim.cross.open_default.target")
local literal = require("lib.nvim.fs.literal")

local M = {}

---The URI schemes `M.open` opens. Callers pass links out of documents, and a
---registered handler of any other scheme is a program of the system.
---@type string[]
M.SCHEMES = { "http", "https", "mailto", "file" }

---A path that is not there, expanded as `vim.ui.open` does it: a leading "~/", and `$NAME`. "~name" is a name.
---@param path string
---@return string
local function expand(path)
  return vim.fs.normalize(path:find("^~[^/]") and "./" .. path or path, { expand_env = true })
end

---What `target` names for an opener outside Windows: an address as it is, a path by the rules of
---`cross.open_default`.
---@param target string
---@return string
local function resolve(target)
  if names.is_url(target) then
    return target
  end
  return names.operand(names.path(target, false, expand))
end

---`target` for `vim.ui.open`, which normalizes a path: that takes the "./" in front of a dash away again and
---reads every leading "~" as the home folder. The whole path has neither in front.
---@param target string  From `resolve`
---@return string
local function for_ui_open(target)
  if not names.is_url(target) and literal.normalize(target):find("^[-~]") then
    return literal.normalize(literal.absolute(target))
  end
  return target
end

---Whether Neovim's own `vim.ui.open` may put the value of a variable into `target`. It does so in what it does not
---take for a URI, `www.example.com/$NAME` and the name of an existing file among them, and has no option against it.
---One the user has put in its place is not judged: it gets the target as it is.
---@param target string
---@return boolean
local function expanded_by_ui_open(target)
  local open = vim.ui.open
  if type(open) ~= "function" or not debug.getinfo(open, "S").source:find("vim[/\\]ui%.lua$") then
    return false
  end
  for name in target:gmatch("%$([%w_]+)") do
    if (vim.uv or vim.loop).os_getenv(name) then
      return true
    end
  end
  return false
end

---@param argv string[]
---@param opts table
---@return integer|nil job
---@return string|nil err
local function start(argv, opts)
  -- a program that is not there raises
  local ok, job = pcall(vim.fn.jobstart, argv, opts)
  if ok and job > 0 then
    return job, nil
  end
  return nil, ("could not start %s"):format(tostring(argv[1]))
end

---Why `target` is not opened, or nil. One letter before the colon is a drive.
---@param target any
---@return string|nil
local function refuse(target)
  if type(target) ~= "string" or target == "" then
    return "empty target"
  end
  if target:find("^[%s%c]") then
    return "the target starts with a space or a control character"
  end
  local scheme = target:match("^(%a[%w+.-]+):")
  if scheme and not vim.tbl_contains(M.SCHEMES, scheme:lower()) then
    return "URI scheme not allowed: " .. scheme:lower()
  end
  return nil
end

---Resolve the argv list for the current platform.
---@param url string
---@param cfg AutoCmds.General.MD.GotoFile.Cfg
---@return string[]|nil
local function resolve_opener(url, cfg)
  if vim.fn.has("macunix") == 1 then
    return cfg.open_cmd_mac or { "open", url }
  end

  if vim.fn.has("unix") == 1 then
    if cfg.open_cmd_wsl and require("lib.nvim.cross.platform.is_wsl")() then
      return cfg.open_cmd_wsl
    end
    return cfg.open_cmd_unix or { "xdg-open", url }
  end

  return nil
end

--- In-place "open URL" via system opener.
---
--- The return value reports whether an opener was *dispatched*, not whether
--- it succeeded — the default path is detached and fire-and-forget. Pass
--- `cfg.on_exit` to observe the actual exit code; that keeps the job attached
--- and skips `vim.ui.open` (whose handle would have to be waited on
--- synchronously).
---@param url string
---@param cfg? AutoCmds.General.MD.GotoFile.Cfg
---@return boolean opened
---@return string|nil err  why it was not
function M.open(url, cfg)
  cfg = cfg or {}

  local why = refuse(url)
  if why then
    return false, why
  end

  local is_wsl = require("lib.nvim.cross.platform.is_wsl")()
  if is_wsl or require("lib.nvim.cross.platform.is_windows")() then
    if not is_wsl and cfg.enable_windows_opener == false then
      return false, "the Windows opener is switched off"
    end
    if not (is_wsl and cfg.open_cmd_wsl) then
      return require("lib.nvim.cross.open_default")(
        url,
        { on_exit = cfg.on_exit, schemes = M.SCHEMES }
      )
    end
  end

  url = resolve(url)

  if not is_wsl and cfg.prefer_ui_open ~= false and not cfg.on_exit and vim.ui and vim.ui.open then
    local whole = for_ui_open(url)
    if not expanded_by_ui_open(whole) then
      local ok, handle = pcall(vim.ui.open, whole)
      if ok and handle then
        return true
      end
    end
    -- Fall through to the argv dispatch: `vim.ui.open` would open something else,
    -- errored, or reported that it found no usable opener on this system.
  end

  local opener = resolve_opener(url, cfg)
  if not opener then
    return false, "no opener for this system"
  end

  -- Replace placeholder if custom arrays were provided like {"open", "<url>"}; in a list of its own, the
  -- caller's is a setting that has to hold for the next target, too.
  opener = vim.tbl_map(function(v)
    return v == "<url>" and url or v
  end, opener)

  if cfg.on_exit then
    -- Exit-code reporting requires keeping the job attached.
    local attached, attach_err = start(opener, {
      on_exit = function(_, code)
        cfg.on_exit(code)
      end,
    })
    return attached ~= nil, attach_err
  end

  local job, err = start(opener, { detach = true })
  return job ~= nil, err
end

--- Quick predicate: looks like a web/URI target.
---@param s string
---@return boolean
function M.is_like(s)
  if s:match("^https?://") or s:match("^file://") then
    return true
  end
  if s:match("^www%.") then
    return true
  end
  if s:match("^[A-Za-z0-9%-_]+%.[A-Za-z]+") then
    return true
  end
  return false
end

--- Deprecated misspelling of `is_like`, kept as an alias so existing call
--- sites keep working. Prefer `M.is_like`.
---@type fun(s: string): boolean
M.is_ike = M.is_like

return M
