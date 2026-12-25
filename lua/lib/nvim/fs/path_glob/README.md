# `lib.nvim.fs.path_glob`

A matcher of whole, `/`-separated paths for the globs of LSP 3.17 (`*`, `**`, `?`,
`[ab]`, `[!a-z]`, `{a,b}`), with the same answers on Neovim 0.11 and 0.12.

```lua
local path_glob = require("lib.nvim.fs.path_glob")

local matches = path_glob.compile("**/*.{lua,md}") -- nil: not a valid glob
if matches then
  matches("lua/a.lua") --> true
end
```

What is a valid glob is decided here, on every Neovim. A valid one is matched by
`vim.glob` on 0.12 where that is right, and by a Vim regex made here otherwise: always on
0.11, whose `vim.glob` reads `[ab]` and `[!a]` as text, a `*` inside braces too, and takes
a broken glob without a word.

- Compile on the main loop, not in a fast callback. The matcher may be called in one.
- `?` and `[...]` take one character, however many bytes it has: `?.md` and `[!a].md`
  match `ä.md`, `[a-ü]` is a range of code points. A character is a code point: an `ä`
  written as `a` and a combining diaeresis (as macOS may name a file) is two.
- A byte that is no UTF-8 counts as one character and equals only itself; inside
  `[...]` it makes the glob invalid.
- A glob with one broken branch of braces (`{a,[b}`, `{a*,b}*`) is not valid.
- Read here on 0.12 too, because its `vim.glob` is off there: `?`, `[!...]`, a class
  together with braces or with characters outside ASCII, a `-` behind a class
  (`v[0-9]-*`), more than one run of `*` (`*b*b`, `**/*.md`), a glob that is no valid
  UTF-8, and more than one `{` (`vim.glob` needs twice the time for each further `{a,b}`).
