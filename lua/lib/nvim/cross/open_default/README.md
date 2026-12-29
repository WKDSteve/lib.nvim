# `lib.nvim.cross.open_default`

Opens a path or URL with the system's default application — the
cross-platform equivalent of double-clicking it in a file manager (the
extension or URL scheme decides the app: PDF → PDF viewer, `.docx` → Word,
`https://` → default browser).

Upstreamed from open.nvim's `handlers/default.lua`, chosen as the most
complete of three independent copies the author had accumulated across
plugins (markdown.nvim's own copy, for one, has no WSL handling at all).

Platform dispatch:

- **Windows (native)**: `rundll32 url.dll,FileProtocolHandler <target>`
  (ShellExecute), a path absolute and with backslashes. On the
  [workstation](#nvim_machine_role) a path goes to `explorer.exe` instead.
  Deliberately not `cmd.exe /C start`: its tokenizer treats a bare `&` as a
  command separator and cuts any link with 2+ query params. And a URL not to
  `explorer.exe`: given `?`, `&` or a `%xx` escape it opens the Documents folder
  instead of the browser. rundll32 reads the rest of its command line as the
  address: a `"` in a URL goes as `%22`, and a URL with a control character
  returns `false` and a message, as does a path with either (WSL likewise).
- **WSL**: a URL goes straight to `rundll32`; a filesystem path is
  converted to its Windows equivalent via `wslpath -w` and handed to the same
  program as on Windows; if `wslpath` fails to produce a path, falls back to `xdg-open`
  for a Linux-side file with no Windows-side equivalent, or returns
  `false, "cannot determine how to open: " .. target"` if `xdg-open` isn't
  present either.
- **macOS**: `open <target>`.
- **Linux (other)**: `xdg-open <target>`; returns `false` with an error if
  `xdg-open` isn't on PATH.

### `NVIM_MACHINE_ROLE`

On Windows and WSL this environment variable decides which program opens a file
or a folder. It is read on every call, in any case, blanks around it ignored
([`cross.machine_role`](../machine_role/README.md)).

| `NVIM_MACHINE_ROLE` | file, folder | URL (also `file:`) |
| --- | --- | --- |
| `workstation` | `explorer.exe "<path>"` | `rundll32.exe` |
| anything else, empty, not set | `rundll32.exe` | `rundll32.exe` |

Both start by their full path, from `%SystemRoot%` (else `%windir%`); on WSL from
the `system32` folder of Windows on `$PATH`. Without either it is the bare name.
The path is always quoted for `explorer.exe`, which otherwise cuts it at a comma
and opens Documents (a drive root, `C:\`, needs no quotes). WSL builds that command
line itself, so a path with a comma goes to `rundll32.exe` there.
`explorer.exe` exits 1 also when it opened the path, which `opts.on_exit` reports
as it is.

A path that exists under exactly the given name is opened under that name: `$` and
`%` are ordinary characters in a file name (`notes/$HOME.md`), only a leading `~` is
resolved. Any other path goes through `lib.nvim.cross.fs.expand_path`
(`$HOME/notes.md`), so a caller that has the real name of a file passes
[`opts.literal`](#optsliteral). In a share (`\\host\…`, on Windows also `//host/…`)
and in a text with `scheme://` in it no variable is expanded: its value would be sent to
that computer. A path that starts with `-` reaches `open`, `xdg-open` and `wslpath`
as `./-name`, not as an option. A URL is handed over untouched on every platform.

The resolved command is spawned detached — via
`lib.nvim.cross.run.run_detached`, or through libuv for the `explorer.exe`
command line of the workstation — so the browser/viewer keeps running after
Neovim exits.

## Usage

```lua
local open_default = require("lib.nvim.cross.open_default")

local ok, err = open_default("~/notes/report.pdf")
local ok2 = open_default("https://example.com/x?a=1&b=2")
if not ok then
  vim.notify("could not open: " .. tostring(err), vim.log.levels.WARN)
end
```

Returns `false, "empty target"` if `target` is not a non-empty string.

## `opts.schemes`

Every URI scheme reaches its registered handler by default, which `ssh:`,
`mailto:` and `magnet:` links need. When `target` comes from untrusted text (a
Markdown link, a search hit), that also includes handlers such as `ms-msdt:` or
`search-ms:` on Windows. Pass the schemes this call may open:

```lua
local ok, err = open_default(link, { schemes = { "http", "https", "mailto" } })
-- link = "ms-msdt:/id x" -> false, "URI scheme not allowed: ms-msdt"
```

Names match in any case, and a bare `www.` target counts as `https`. Paths are
not judged. A value that is not a list of strings returns `false` and opens
nothing, so a typo cannot turn the limit off.

## `opts.literal`

For the real name of a file, such as a buffer name or a directory entry: it is never
taken for a URL, `$NAME` in it is no variable, and only a leading `~/` is resolved.

```lua
open_default(vim.api.nvim_buf_get_name(0), { literal = true })
```

A file that does not exist returns `false, "no such file or directory: …"`.

## `opts.on_exit`

By default the opener is spawned detached (via `lib.nvim.cross.run.run_detached`)
and the `ok` return says only that a command was *dispatched*. Pass
`opts.on_exit` to observe the real
exit code:

```lua
open_default(url, {
  on_exit = function(code)
    if code ~= 0 then
      vim.notify("opener exited " .. code, vim.log.levels.WARN)
    end
  end,
})
```

This is the one piece of surface absorbed from this repo's former, less
complete URL-opener module, removed 2026-09-06 once every caller had
migrated to this function directly.
