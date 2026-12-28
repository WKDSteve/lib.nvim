# `lib.nvim.fs.helper`

The client of the file helper: `filetree-helper`, a small read-only program (Rust) that filetree.nvim
builds and releases. It lists the files below a folder with the ignore rules of ripgrep, adds up the
size of a folder and watches a folder tree, also on Linux. One process per Neovim serves every plugin;
most callers want `lib.nvim.fs.fast`, which falls back to `fd`, `rg` and Lua without it.

## Which program

The mode decides, first match wins:

1. `configure(mode)` (specs, or after installing the program during a session)
2. the provider a plugin set with `set_mode_provider(fn)` (filetree.nvim hands over `native.fs.helper`)
3. `vim.g.lib_fs_helper`
4. `"auto"`

`"auto"` uses `default_path()`, `stdpath("data") .. "/filetree-helper/filetree-helper[.exe]"`, where
`require("filetree.native.fs.helper").build()` puts it. `false` uses none; a path uses exactly that
program.

### The workstation

On a machine with `NVIM_MACHINE_ROLE=workstation` (in any case, blanks around it ignored) no program is started, neither by
`"auto"` nor by a path from `configure()`, the provider or `vim.g.lib_fs_helper`: nothing native runs
there before the EDR check. `version_of()` runs nothing either. A refused path is told once
(`vim.notify`), `health()` (in `:checkhealth filetree`) warns about it, `state().refused` is true, and listings go on with `fd`,
`rg` or Lua. There is no setting that lifts this.

Before Neovim leaves, the running helper is stopped and awaited (`VimLeavePre`): Neovim would otherwise end it itself,
which on Windows also reaches unrelated processes ([`cross.stop_job`](../../cross/stop_job/README.md)).

## Usage

```lua
local helper = require("lib.nvim.fs.helper")

local gen = helper.request("walk", root, function(kind, payload)
  -- "files" (a batch), "done" ({ ok, files, ms }), "error" (text), "lost" (the helper ended)
  return kind == "files" -- true: more answers wanted
end, { hidden = false, max_depth = 3 })
helper.drop(gen, "cancel")
```

Methods: `walk` (with options, protocol 3), `size`, `watch` (then `tell(gen, "follow", dir)`,
`drop(gen, "unwatch")`). The protocol is described at the top of `helper/src/main.rs` in filetree.nvim.
The helper is started with `FILETREE_HELPER_SINK=lib.nvim.fs.helper` and answers through
`require('lib.nvim.fs.helper').on(kind, gen, payload)`, the only thing it can make the editor do.

Before the program is started it is asked `--version`, asynchronously: the editor loop is never held.
The request that triggers this check is **not** taken (`request()` returns nil, the caller goes on with
the next tier); the helper starts as soon as the answer is good, and later requests find it running.
Protocols 3 and 4 are taken (`speaks(protocol)`; 4 is 3 and an index with fuzzy matching, which this module
does not ask for yet). One that speaks another (an old build below `stdpath("data")/filetree-helper/`) counts as one
that could not start; `require("filetree.native.fs.helper").build()` puts a matching one there. One that
does not answer within `PING_TIMEOUT_MS` is ended, and requests in the next `PING_RETRY_PAUSE_MS` go to
the next tier at once; the first check after that waits `PING_RETRY_TIMEOUT_MS` (a fresh build checked
by the virus scanner, a loaded machine), and only a second miss counts as an end. `state().checking`
is true while a check runs.

A helper that ends or cannot start is not started again in the session: every open request gets
`"lost"`, and the user is told once. `state()` and `health(ok, info, warn)` say what is going on,
with the version and protocol of the program (from `--version`).
