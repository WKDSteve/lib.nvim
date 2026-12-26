# lib.nvim.cross.batch_argv

Says whether an argument list may start a Windows batch file (`.cmd` / `.bat`).

Windows runs a batch file through `cmd.exe /c`, which reads the command line again. libuv
(`uv.spawn`, `vim.system`, `jobstart`) quotes for the C runtime only, so a file called `a&b.ts`
handed to `tool.cmd` makes cmd.exe run `b.ts` as a second command. This module does not quote: it
says no.

```lua
local batch_argv = require("lib.nvim.cross.batch_argv")

local ok, err = batch_argv.check({ prettier_cmd, "--write", filename })
if not ok then
  return notify.error("prettier not started: " .. err)
end
```

| Function         | Returns                                                                 |
| ---------------- | ----------------------------------------------------------------------- |
| `check(argv)`    | `true`, or `false, reason`. Always `true` off native Windows and for a program that is no batch file. |
| `check_words(words)` | For words put unquoted onto a `cmd /c` line: refuses `^ % ! & \| < > "`, control characters, overlong UTF-8 forms, `(` and `)`. Every system. |
| `check_cmd(argv)`   | For a command line of `cmd.exe` itself (`cmd.exe /c <word> ...`): a word libuv leaves unquoted must hold nothing cmd.exe reads. Every system. |
| `is_batch(path)` | Whether `path` ends in `.cmd` or `.bat` (dots and blanks at the end ignored). |

Refused for a batch file:

- in any word: `^ % ! & | < > "` and control characters;
- in any word: overlong UTF-8 forms (libuv decodes them, so bytes no check reads as `&` arrive as
  `&`);
- `(` or `)` in an argument without white space;
- a program path with `( ) , ; =` or a leading `@` (with white space in it: `( ) @`);
- a program path without white space that holds a blank beyond ASCII (U+00A0, U+3000, ...): cmd.exe
  ends the program name there;
- white space in the program path and in an argument at once (cmd.exe then drops the quotes).

Where it matters, start the program behind the batch file instead (npm's `.cmd` shims only call
`node <script>`): then no `cmd.exe` is involved and every name is fine.

A program named without its folder or extension (`prettier`) is looked up on PATH as `vim.system` and
`jobstart` do it, and judged by the path found.

What `check` does not say:

- a batch file that reads `%1`, `%2`, ... instead of `%*` gets a word without white space in pieces:
  cmd.exe splits it at `,`, `;`, `=` and U+00A0. Nothing more is started, the arguments are others;
- beyond about 8000 characters cmd.exe refuses the whole line: nothing starts, exit code 1.
