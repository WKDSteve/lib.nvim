# `lib.nvim.fs.foreign_host`

The other computer a path or a `file:` URI is on, by its text alone.

On Windows a look at `//server/share/x` (`fs_stat`, `filereadable`, `fnamemodify(":p")`, …)
connects to that computer: the editor waits for it, and the account signs in there. Code
that looks at a path by itself — a preview, a hover, a menu — asks here first and leaves
such a path to a key of the user.

```lua
local foreign_host = require("lib.nvim.fs.foreign_host")

foreign_host("//Server/share/x.md")  --> "server"
foreign_host("/home/me/x.md")        --> nil
foreign_host("//./pipe/x")           --> ""
```

| Answer | Meaning |
| ------ | ------- |
| `nil` | on this computer |
| a name, in lower case | on that computer |
| `""` | on another computer, but the text does not say clearly which one |

`""` is true in Lua: `if foreign_host(path) then` covers both kinds. It is never the
computer of a project, so compare names only when they are not empty.

## What counts

- `/` and `\`, also mixed, and any number of them from two on.
- `file:` URIs: the computer in the authority or in the path, percent-escapes decoded once,
  the scheme in any case, also behind blanks and `url:`, which Windows drops. `file://C:/x` is the drive, as in [`lib.nvim.uri`](../../uri/README.md).
- `\\?\UNC\server\…`, `\\.\UNC\…` and `\??\UNC\…` name the computer. `\\?\C:\…` and
  `\\?\Volume{…}\…` are on this one; every other device path answers `""`.
- `..` that leads above the share answers `""`, and so does any `..` in a device path.
- `localhost` and `wsl.localhost` are names like any other: a look there goes over the network too.
- The name is what the text has, with a port if there is one: `server:445` is not `server`.

## What it does not do

- No access to the disk, no look at the system: the answer is the same everywhere. A caller
  that only cares on Windows asks that itself.
- A mapped drive or a link that leads to a share looks like a local path.
- It does not judge whether the text is a path: `// a comment` is answered like one.
- Text for the system's handler goes through
  [`fs.open.is_program`](../open/is_program/README.md)`.link`, which is stricter in what it
  decodes and allows `localhost`.
