---@module 'lib.nvim.cross.copy_html_to_clipboard'
--- Put HTML on the system clipboard as rich text, next to a plain-text form of it: what a browser does when you copy
--- out of a page, so a paste into a ticket, a mail or a chat keeps links, lists and tables.
---
--- `lib.nvim.cross.copy_to_clipboard` is text-only, and Neovim's `+` register has no notion of a format, so this
--- always goes to an OS tool:
---
--- - native Windows: PowerShell `-STA` (`powershell.exe`, else `pwsh`) with a `DataObject` that carries the
---   clipboard format "HTML Format" (`M.cf_html`) and the plain text;
--- - WSL: the same through `powershell.exe`;
--- - Linux: `wl-copy --type text/html` under Wayland, `xclip -t text/html` under X11, then whichever of the two is on
---   PATH. One clipboard target only: the HTML, without the plain text;
--- - macOS: not supported (`pbcopy` writes plain text only); `plan` says so.
---
--- **No text ever enters a command string.** The PowerShell script is a constant; the HTML and the text reach it as
--- base64 in a JSON object on stdin (no `-EncodedCommand`), and `wl-copy`/`xclip` read the HTML on stdin.
---
--- ```lua
--- local html = require("lib.lua.markdown_html").text_to_html(markdown)
--- require("lib.nvim.cross.copy_html_to_clipboard")(html, markdown, function(ok, err)
---   if not ok then vim.notify(err, vim.log.levels.WARN) end
--- end)
--- ```

local M = {}

--- The Windows clipboard format "HTML Format": a header that says, in bytes, where the page and the fragment start
--- and end, then the page. Pure.
---@param fragment string UTF-8 HTML
---@return string
function M.cf_html(fragment)
  local head_fmt =
    "Version:0.9\r\nStartHTML:%010d\r\nEndHTML:%010d\r\nStartFragment:%010d\r\nEndFragment:%010d\r\n"
  local before = "<html><body>\r\n<!--StartFragment-->"
  local after = "<!--EndFragment-->\r\n</body></html>"
  local head_len = #head_fmt:format(0, 0, 0, 0)
  local start_html = head_len
  local start_frag = start_html + #before
  local end_frag = start_frag + #fragment
  local end_html = end_frag + #after
  return head_fmt:format(start_html, end_html, start_frag, end_frag) .. before .. fragment .. after
end

-- Constant script text: reads `{ "html": base64, "text": base64 }` from stdin, so no text is ever part of the
-- command line. `-STA` is required by the WinForms clipboard.
local WINDOWS_SCRIPT = table.concat({
  "$ErrorActionPreference = 'Stop'",
  "$j = [Console]::In.ReadToEnd() | ConvertFrom-Json",
  "$hb = [Convert]::FromBase64String($j.html)",
  "$t = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($j.text))",
  "Add-Type -AssemblyName System.Windows.Forms",
  "$d = New-Object System.Windows.Forms.DataObject",
  -- The bytes go in as a stream: a string would be stored in the ANSI code page, and every umlaut would reach the
  -- target as an invalid UTF-8 sequence.
  "$d.SetData([System.Windows.Forms.DataFormats]::Html, (New-Object System.IO.MemoryStream (,$hb)))",
  "if ($t -ne '') { $d.SetText($t, [System.Windows.Forms.TextDataFormat]::UnicodeText) }",
  "[System.Windows.Forms.Clipboard]::SetDataObject($d, $true)",
}, "; ")

M._windows_script = WINDOWS_SCRIPT

---@class Lib.Cross.HtmlClipboard.Platform
---@field windows boolean native Windows (not WSL)
---@field wsl boolean
---@field macos boolean
---@field linux boolean Linux outside WSL
---@field wayland boolean `$WAYLAND_DISPLAY` is set
---@field x11 boolean `$DISPLAY` is set
---@field has fun(bin: string): boolean whether `bin` is on PATH

---@class Lib.Cross.HtmlClipboard.Plan
---@field argv string[] the process to run
---@field input "json"|"html" what it reads on stdin: the JSON object of `WINDOWS_SCRIPT`, or the bare HTML
---@field text boolean whether the plain text reaches the clipboard too
---@field forks? boolean the tool leaves a background child owning the selection: no stdout/stderr pipes

---@param bins string[]
---@param has fun(bin: string): boolean
---@return string|nil
local function first_available(bins, has)
  for _, bin in ipairs(bins) do
    if has(bin) then
      return bin
    end
  end
  return nil
end

---@param ps string
---@return Lib.Cross.HtmlClipboard.Plan
local function powershell_plan(ps)
  return {
    argv = { ps, "-NoProfile", "-NonInteractive", "-STA", "-Command", WINDOWS_SCRIPT },
    input = "json",
    text = true,
  }
end

--- How to copy HTML on `platform`. Pure: runs nothing, so every platform's choice can be checked from any other one.
---@param platform Lib.Cross.HtmlClipboard.Platform
---@return Lib.Cross.HtmlClipboard.Plan|nil plan
---@return string|nil err why nothing can copy HTML here
function M.plan(platform)
  local has = platform.has

  if platform.windows then
    local ps = first_available({ "powershell.exe", "pwsh" }, has)
    if not ps then
      return nil, "neither powershell.exe nor pwsh is on PATH"
    end
    return powershell_plan(ps)
  end

  if platform.wsl then
    if not has("powershell.exe") then
      return nil, "powershell.exe is not reachable from WSL"
    end
    return powershell_plan("powershell.exe")
  end

  if platform.macos then
    return nil, "no HTML clipboard on macOS yet: pbcopy writes plain text only"
  end

  if platform.linux then
    local preferred = {}
    if platform.wayland then
      preferred[#preferred + 1] = "wl-copy"
    end
    if platform.x11 then
      preferred[#preferred + 1] = "xclip"
    end
    local bin = first_available(preferred, has) or first_available({ "wl-copy", "xclip" }, has)
    if not bin then
      return nil, "no HTML-capable clipboard tool: install wl-clipboard (Wayland) or xclip (X11)"
    end
    -- Both tools fork a child that keeps serving the selection, and that child inherits stdout/stderr: with pipes,
    -- `vim.system` would report the exit only once another program takes the clipboard.
    if bin == "wl-copy" then
      return {
        argv = { "wl-copy", "--type", "text/html" },
        input = "html",
        text = false,
        forks = true,
      }
    end
    return {
      argv = { "xclip", "-selection", "clipboard", "-t", "text/html" },
      input = "html",
      text = false,
      forks = true,
    }
  end

  return nil, "no HTML clipboard on this platform"
end

--- The platform as `M.plan` sees it, read from the running Neovim.
---@return Lib.Cross.HtmlClipboard.Platform
function M.detect()
  local wsl = require("lib.nvim.cross.platform.is_wsl")()
  local function env(name)
    return vim.uv.os_getenv(name) or ""
  end
  return {
    windows = require("lib.nvim.cross.platform.is_windows")() and not wsl,
    wsl = wsl,
    macos = require("lib.nvim.cross.platform.is_macos")(),
    linux = require("lib.nvim.cross.platform.is_linux")() and not wsl,
    wayland = env("WAYLAND_DISPLAY") ~= "",
    x11 = env("DISPLAY") ~= "",
    has = require("lib.nvim.core").has_exec,
  }
end

--- The `vim.system` options for `plan`: what it reads on stdin, and no stdout/stderr pipes for a tool that forks.
---@param plan Lib.Cross.HtmlClipboard.Plan
---@param html string
---@param text string|nil
---@return vim.SystemOpts
function M.system_opts(plan, html, text)
  local opts = { text = true }
  if plan.input == "json" then
    opts.stdin = vim.json.encode({
      html = vim.base64.encode(M.cf_html(html)),
      text = vim.base64.encode(text or ""),
    })
  else
    opts.stdin = html
  end
  if plan.forks then
    opts.stdout = false
    opts.stderr = false
  end
  return opts
end

--- Copy `html` to the clipboard as rich text, `text` as its plain form where the platform takes both. Asynchronous;
--- `on_done(ok, err)` runs on the main loop once the tool has finished (or at once, scheduled, when it cannot start).
---@param html string
---@param text? string
---@param on_done? fun(ok: boolean, err: string|nil)
---@return nil
function M.copy(html, text, on_done)
  local function finish(ok, err)
    if on_done then
      vim.schedule(function()
        on_done(ok, err)
      end)
    end
  end

  if type(html) ~= "string" or html == "" then
    return finish(false, "no HTML given")
  end
  local plan, plan_err = M.plan(M.detect())
  if not plan then
    return finish(false, plan_err)
  end

  local argv = plan.argv
  if argv[1] == "powershell.exe" or argv[1] == "pwsh" then
    argv = { require("lib.nvim.cross.executable").powershell(argv[1]), unpack(argv, 2) }
  end
  local started, err = pcall(vim.system, argv, M.system_opts(plan, html, text), function(obj)
    if obj.code == 0 then
      return finish(true, nil)
    end
    local msg = vim.trim(obj.stderr or "")
    finish(
      false,
      ("%s failed (exit %d)%s"):format(plan.argv[1], obj.code, msg ~= "" and (": " .. msg) or "")
    )
  end)
  if not started then
    finish(false, ("could not start %s: %s"):format(plan.argv[1], tostring(err)))
  end
end

return setmetatable(M, {
  __call = function(_, html, text, on_done)
    return M.copy(html, text, on_done)
  end,
})
