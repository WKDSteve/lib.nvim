# `lib.nvim.fs.path_shorten`

Shorten a path for display, in one of two independent styles selected via
`opts.style`.

## Usage

```lua
local path_shorten = require("lib.nvim.fs.path_shorten")

path_shorten("/home/user/projects/big-repo/src/deep/nested/file.lua", 30)
--> "/…/file.lua"   (style "fit", the default; Linux/macOS)
path_shorten("/home/user/projects/big-repo/src/deep/nested/file.lua", nil, { style = "label" })
--> "~/..../nested/file.lua"   (with /home/user as the home folder)
```

## `"fit"` style (default)

If `path` already fits `max_len` (in bytes), it is returned unchanged.
Otherwise the answer is `<root or drive>/<ellipsis>/<filename>`: all middle
segments collapse into one ellipsis (`"…"` by default), however much budget is
left. When even that does not fit, it is the ellipsis plus as many trailing
characters as fit (of the filename, or of the whole path), never cut inside a
character. `max_len` must be a number `>= 1`; otherwise `path` is returned
unchanged.

The path is split at the platform's separator only. On Windows that is `\`, so
a path written with `/` is not split and only its tail is kept.

## `"label"` style

Always renders `<root>/<ellipsis>/<parent>/<file>` (ellipsis defaults to
`"...."`, distinct from `"fit"`'s default), *ignoring* `max_len` entirely —
ported from Harpoon's menu-label formatter. It resolves the real path
(`vim.uv.fs_realpath`) and rewrites it relative to the home directory (`~`),
a Windows drive, a UNC share, or `/`, showing only the immediate parent
directory's name rather than the full ancestor chain. This is an independent
algorithm from `"fit"`; only the top-level dispatch and the "ellipsis marker"
concept are shared.

## Options — `opts`

| Field      | Type                 | Default            | Applies to |
|------------|----------------------|--------------------|------------|
| `style`    | `"fit"` \| `"label"` | `"fit"`            | both       |
| `ellipsis` | `string`             | `"…"` / `"...."`   | both (different default per style) |

Non-string `path` is returned unchanged (no error).
