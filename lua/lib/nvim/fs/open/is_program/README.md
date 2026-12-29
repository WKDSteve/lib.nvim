# `lib.nvim.fs.open.is_program`

Whether opening a file with the system's handler would run it instead of showing
it. For a plugin that opens links from the text of a document.

```lua
local is_program = require("lib.nvim.fs.open.is_program")

local why = is_program.link(target)
if why then
  return notify.warn("not opened, the link " .. why .. ": " .. target)
end
```

| Function | Answer |
| --- | --- |
| `link(target, system?)` | why a `file:` link may not be opened: `"names a program"`, `"names another computer"`, `"contains a control character"`; `nil` for any other link and for a file that is only shown |
| `path(path, system?)` | `true` when the system's handler would run the file of that name |

`asks_schemes` is `true` when [`ask_program`](../ask_program/README.md) asks about an
address of any scheme but `http`, `https` and `mailto` (`vscode:`, `ssh:`, ...). An older
lib.nvim has no such field and passes the address to `open` without a word. Plugins are
updated one by one, so a caller that hands on such addresses looks at it, and asks or
refuses itself when it is missing:

```lua
if not is_program.asks_schemes then
  return notify.warn("not opened, lib.nvim is too old to ask about it: " .. address)
end
```

What counts as a program:

- **By name**, on every system: the types a system runs or that point at
  something it runs (`exe`, `bat`, `lnk`, `url`, `hta`, `msc`, `reg`, `ps1`,
  `desktop`, `app`, ...). On Windows and WSL a longer list, on Windows also
  everything in `PATHEXT`. A folder counts only as a macOS bundle.
- **By file**, on Linux and macOS: a regular file with an executable bit. A
  symlink is judged by its own name and by what it leads to. The bit does not
  count when both names are those of a document, image, sound or video (`pdf`,
  `png`, `mp3`, `mp4`, ...): a viewer opens them, and on some drives (NTFS, FAT)
  every file has the bit. The list of programs comes first.

A link is read as it stands and decoded, with and without what follows a `#` or
`?`. A file on another computer is not touched to answer. On Windows and WSL a
device path (`\\?\`, `\\.\`, `\??\`) counts as one, since it can lead there.

A path the user chose is no link: `cross.open_default` does not ask this module.
