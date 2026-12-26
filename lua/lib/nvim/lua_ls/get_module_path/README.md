Converts an absolute file path into the Lua require-style module path
`lua-language-server` (and `require`) expect, by locating the `/lua/` segment
in the path and transforming everything after it: backslashes are normalized
to `/` first, the `.lua` extension is stripped, a trailing `/init` segment is
stripped, and the remaining `/`-separated path is joined with `.`.

Returns `nil` when the path contains no `/lua/` segment at all (nothing to
anchor the module path on). In a path with more than one `lua` directory, the
first `/lua/` whose parent is a repository root (has a `.git`) or a
`runtimepath` entry is used; if none qualifies, the first occurrence.

Example: `…/plugin/lua/lib/nvim/fs/is_dir/init.lua` → `lib.nvim.fs.is_dir`.
