# `lib.nvim.cross.copy_html_to_clipboard`

Put **HTML on the system clipboard as rich text**, next to its plain text:
what a browser does when you copy out of a page. A paste into a ticket, a mail
or a chat then keeps links, lists and tables. Asynchronous, reports through a
callback.

[`copy_to_clipboard`](../copy_to_clipboard/README.md) is text-only, and
Neovim's `+` register knows no formats, so this always goes to an OS tool:

| Platform | Tool | Plain text too |
| --- | --- | --- |
| Windows (native) | `powershell.exe` (else `pwsh`) `-STA`, a `DataObject` with "HTML Format" | yes |
| WSL | `powershell.exe`, the same script | yes |
| Linux, Wayland | `wl-copy --type text/html`, the HTML on stdin | no |
| Linux, X11 | `xclip -selection clipboard -t text/html`, the HTML on stdin | no |
| macOS | not supported: `pbcopy` writes plain text only; `on_done` says so | — |

On Linux the tool for the detected display server is tried first, then
whichever of `wl-copy`/`xclip` is on PATH. Both offer one target, so a paste
into a plain-text field gets nothing there; `xsel` cannot announce a type.

## No text ever enters a command string

The PowerShell script is a constant. The HTML (wrapped as "HTML Format",
`M.cf_html`) and the text reach it as base64 inside a JSON object on stdin, not
through `-EncodedCommand`. The HTML goes onto the clipboard as UTF-8 bytes in a
stream: as a string it would be stored in the ANSI code page, and every umlaut
would arrive as an invalid UTF-8 sequence. `wl-copy` and `xclip` read the HTML
on stdin.

## Known limits

- `xclip` and `wl-copy` fork a child that keeps serving the selection. They run
  without stdout/stderr pipes, otherwise `on_done` would only fire once another
  program takes the clipboard; their failures report the exit code only.
- WSL is checked through `plan` only, not by hand.

## Usage

```lua
local markdown = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
local html = require("lib.lua.markdown_html").text_to_html(markdown)

require("lib.nvim.cross.copy_html_to_clipboard")(html, markdown, function(ok, err)
  if not ok then
    vim.notify(err, vim.log.levels.WARN)
  end
end)
```

`on_done(ok, err)` always runs on the main loop: once the tool has exited, or
at once (scheduled) when nothing can copy HTML here or `html` is empty.

## API

```lua
copy_html_to_clipboard(html: string, text?: string, on_done?: fun(ok: boolean, err: string|nil))  -- callable module
M.copy(html, text?, on_done?)
M.plan(platform): Plan|nil, err             -- pure: the argv and what goes on stdin, for a platform
M.detect(): Platform
M.system_opts(plan, html, text?): vim.SystemOpts
M.cf_html(fragment: string): string         -- pure: the Windows "HTML Format" with its byte offsets
```

Tests: `TESTS/copy_html_to_clipboard_spec.lua`.
