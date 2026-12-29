# `lib.nvim.fs.open.ask_program`

Asks before the system's handler runs a program that the text of a buffer names.
For a plugin that opens paths from a document; a file the user picked needs no
question.

```lua
local ask_program = require("lib.nvim.fs.open.ask_program")

local ok = ask_program(path, function()
  return require("lib.nvim.cross.open_default")(path)
end, notify.warn)
```

`ask_program(path, open, warn?, opts?)` calls `open` at once unless
[`is_program.path`](../is_program/README.md) says the system would run the file.
Then it asks through [`ui.dialog`](../../../ui/dialog/README.md)`.yesno`: the
question shows the full path (and what a symlink leads to), starts on "No" and
ignores keys typed before it was there.

A path on another computer ([`foreign_host`](../../foreign_host/README.md)) is
asked about before anything looks at it, with the name of the computer: on
Windows the look alone signs in there. If it turns out to be a program, the
question above follows. The computers the user works on are not asked about.

An address is opened at once only when it is a complete `http://`, `https://` or
`mailto:` address (any case, nothing in front) or a `www.` host. What the system
starts for any other scheme (`ms-settings:`, `vscode:`, `search-ms:`, `ssh:`,
`javascript:`, `url:https://...`) cannot be said here, so it is asked about as
unclear, on every system. A lib.nvim that does so has the mark
[`is_program.asks_schemes`](../is_program/README.md).

| System | Asked about |
| --- | --- |
| Windows | a path and a `file:` address on another computer |
| WSL | such an address; `//server/x` only when Linux has no such file, as the text then reaches `xdg-open` as it is |
| Linux, macOS | `file://server/x`; `//server/x` is an ordinary path there |

`file://localhost/x` is on this computer: handlers take the name off. It is not
asked about as another one, a program there still is. Everything that is not
exactly that is: `//localhost/c$`, `file:////localhost/c$`, `localhost:80`, and
`file://localhost//server/x`, which can lead on to a share.

| Option | Meaning |
| --- | --- |
| `own` | paths on the computers the user works on; default: the current file and the working directory. One that is not clearly named never counts |
| `system` | `"windows"`, `"wsl"` or `"other"`; default: the one Neovim runs on. Also decides which types are programs |
| `computer_only` | `true`: only the question about the computer, none about a scheme. For a caller that hands the file to a program that shows it, such as a browser |
| `host_asked` | `true`: the user has already said yes to the computer of this very path; a program is still asked about. For a caller that looks at the path itself, and so has to ask first: nobody is asked twice |

| Return | Meaning |
| --- | --- |
| what `open` returned | nothing to ask |
| `nil` | the question is on screen; `open` is called after a yes |
| `false` | no user interface, or an address with a control character: not opened, `warn` got the message |

A `file:` address, however it is spelled (`url:file:` too, which Windows takes), is asked about like the path it stands
for: first the computer, then the program, each at most once. That goes for a
name behind a `#` or `?` and for one that is escaped twice
([`is_program.link`](../is_program/README.md)), too. When it cannot be said what
the address names, the question says so. `open` is called as it is: the address
is not replaced by a path. A question that `open` itself asks here about the
program just agreed to is answered already. It is the same program when it is
named the same way, read against the same working directory or drive, and a
link still leads where it led; on Windows `/` and `\` count as one. Any other
spelling is asked about again.

A name with a colon (`note:1.md`) is an address only when no file is called that, and never with a folder in front
(`./note:1.md`). A text with `://` or a `..` step, and on Windows any text with a scheme, is an address in any case: the opener takes
it for one. On Windows and from WSL quotes and other signs in front of a scheme do not hide it, as a handler may drop
them, and on every system neither does a variable that `cross.open_default` puts in (`${EMPTY}vscode:x`).

A `url:` in front of a path is taken off before both questions on Windows and from WSL: the handler of Windows does the
same and opens what is left. In front of another address it is asked about, and elsewhere it is a scheme like any other;
a file that is there under the whole name (`url:run`) is judged as that file.

On Windows and from WSL, a path with `%NAME%` in it and a name without an extension behind `url:` (`url:calc`) are
asked about as unclear: what Windows makes of them cannot be said here.

From WSL an address with a scheme (`file:`, `url:`, `scheme://`, or one with `..` in it), and on Windows any, is never
looked at as a path: Windows drops what stands before a `..` and would see another file than the address names.
