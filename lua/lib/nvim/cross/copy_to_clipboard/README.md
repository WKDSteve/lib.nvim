# `lib.nvim.cross.copy_to_clipboard`

Cross-platform clipboard write, returning a plain `boolean` (or, with a
callback, answering later without blocking the editor).

Tries Neovim's `+` register first (`vim.fn.setreg`), so every provider Neovim
knows counts: `g:clipboard`, the platform's tools, tmux, OSC 52. Without one
the register is left alone (each access would only print "clipboard: No
provider"). If the register does not take the text, falls through to an OS-appropriate external
tool, with `text` always piped via **stdin** — never interpolated into a
shell command string. String interpolation into `xclip`/`wl-copy` calls was
a real command-injection bug fixed here: a `text` value containing shell
metacharacters could execute arbitrary commands.

Platform fallback order:

- **macOS**: `pbcopy`.
- **Linux (non-WSL)**: picks `wl-copy` under Wayland or `xclip`/`xsel` under
  X11, detected via `$WAYLAND_DISPLAY`/`$DISPLAY`; if the display-server
  guess doesn't pan out, falls back to trying every known tool (`wl-copy`,
  `xclip -selection clipboard`, `xsel --clipboard --input`) regardless.
- **Windows (native, not WSL)**: pipes into `Set-Clipboard` via PowerShell.
- **WSL**: `clip.exe` (resolved on PATH), with an absolute-path fallback at
  `/mnt/c/Windows/System32/clip.exe` if PATH resolution fails.

External tools are tried only where `vim.system` exists, and only when the
binary is resolvable on PATH (via `lib.nvim.core.has_exec`; the Windows
PowerShell call is not checked, and the absolute WSL `clip.exe` path only has to
be readable); if neither the
register write nor any applicable external tool succeeds, returns `false` and
the reason, e.g. `"no clipboard provider, no clipboard program found"` or
`"no clipboard provider, failed: xclip"`.

## Usage

```lua
local copy_to_clipboard = require("lib.nvim.cross.copy_to_clipboard")

local ok, err = copy_to_clipboard("some text")
if not ok then
  vim.notify("clipboard copy failed: " .. err, vim.log.levels.WARN)
end
```

## Without waiting: `copy_to_clipboard(text, on_done)`

The blocking form waits for the external tool; on Windows that is a
PowerShell start, 150-800 ms of a frozen editor per copy. For a keypress pass
a callback instead: the call returns `nil` at once and `on_done(ok, err)`
runs later on the main loop (always on a later tick, also when the `+` register
took the text right away).

```lua
copy_to_clipboard(path, function(ok, err)
  vim.notify(ok and ("copied " .. path) or ("clipboard copy failed: " .. err))
end)
```

Background writes keep the order of the calls: one tool runs at a time, a
copy made meanwhile waits, and a newer waiting copy replaces an older one
(both callers get the answer of the write that ran), so the clipboard always
ends with the last text. A blocking copy first waits for background writes
still running, and so does `VimLeavePre` (quitting right after a copy keeps
it). A tool that runs longer than 10 s is killed and counts as failed.
