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

Neovim 0.12's `vim.glob` refuses a broken glob and knows the whole syntax, so it is
used there. The one of 0.11 reads `[ab]` and `[!a]` as text, a `*` inside braces too,
and takes a broken glob without a word; there the glob is checked and turned into a
Vim regex here.

- Compile on the main loop, not in a fast callback. The matcher may be called in one.
- With a `-` behind a class (`v[0-9]-*`) or more than one run of `*` (`*b*b`,
  `**/*.md`), `vim.glob` of 0.12 is off in places: it refuses a valid glob or misses
  names. Such a glob is read here on 0.12 too.
- Where it is read here, `?` and `[!a]` count characters; where `vim.glob` reads it,
  they count bytes (only matters outside ASCII).
- Where braces are half broken (`{a,[b}`) the own reader refuses, `vim.glob` takes
  some of them.
