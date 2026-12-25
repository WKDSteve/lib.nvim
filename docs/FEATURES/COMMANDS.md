# Commands, keymaps & automation

Standardized wrappers around Neovim's own command/autocmd/keymap APIs — sane
defaults, defensive callbacks, and (for the biggest surface here, the
subcommand composer) a whole declarative framework other plugins build their
own `:Verb` commands on top of.

## Defensive user commands

A drop-in replacement for `nvim_create_user_command`/
`nvim_buf_create_user_command` that survives config hot-reload (an existing
command is silently overwritten rather than raising `E174`) and never lets a
callback error escape uncaught.

- **Module:** `lib.nvim.bindings.usercmd` (`create`)
- **Config:** defaults applied when omitted — `opts.desc = ""`, `opts.nargs =
  0`, `opts.force = true`

```lua
local usercmd = require("lib.nvim.bindings.usercmd")
usercmd.create("MyCmd", function(args) print(args.fargs[1]) end, { nargs = "?" })
usercmd.create("TableView", handler, { buffer = true })  -- current-buffer-local
```

A function `callback` is wrapped in `pcall`; a failure is reported via
`lib.nvim.notify` (tagged `[lib.nvim.bindings.usercmd]`) naming the command, instead of
propagating the raw error.

## Subcommand composer

### The most widely-used module in the whole library — 30+ consuming plugins.
Turns the `:VerbFeatureA`/`:VerbFeatureB` anti-pattern into
`:Verb feature-a`/`:Verb feature-b`: one declarative route-tree spec produces
one real user command with subcommand dispatch, `<Tab>` completion at every
level, and generated Markdown docs, all read from the same tree so behavior
and docs can never drift.

- **Tab:** true
- **Module:** `lib.nvim.bindings.usercmd.composer` (`verb`, fluent builder,
  `register_type`, `document`, `check_all`, `checkhealth`)
- **Usage:** `require("lib.nvim.bindings.usercmd.composer")`,
  `require("lib").composer`, or `require("lib").usercmd.composer`

### Basic route spec

```lua
local composer = require("lib.nvim.bindings.usercmd.composer")

composer.verb("Replace", {
  desc    = "Text replacement operations",
  default = function(ctx) require("myplugin").prompt() end,
  routes  = {
    { path = { "buffer" }, desc = "Replace within the current buffer",
      run = function(ctx) require("myplugin").buffer() end },
    { path = { "cwd" }, args = { { name = "root", type = "DIR", optional = true } },
      run  = function(ctx) require("myplugin").cwd(ctx.args.root) end },
  },
})
```

**CDX:** `require("myplugin")` above is a stand-in. replacer.nvim's real
`:Replace`/`:Surround` registration (`command.lua`, `surround.lua`) does use
this composer module, but only single `path = {}` root routes that forward
`ctx.raw` into its pre-existing parser — it never declares a
`buffer`/`cwd`/`surround` subcommand tree, and the module has no
`replace_prompt()`/`.buffer()`/`.cwd()`/`.surround()` functions (its real
public API is just `setup()`/`run()`). See `lib.nvim-composer.txt` for the
same note against its own USAGE example.

`:Replace <Tab>` completes `buffer | cwd`, bad input is reported with the
route's own usage instead of a raw command error. A fluent builder form
(`composer.verb("Replace"):desc(...):route(...):build()`) is equivalent.

### Argument types, flags, and bare `key=value`

Each declared argument carries both validation and `<Tab>` completion —
`STRING`, `INT`, `FLOAT`, `BOOL`, an `enum`, `PATH`/`DIR`/`FILE`/`BUFFER`/`WINDOW`, or a
custom type registered once via `composer.register_type`. Routes may
additionally declare `flags` (`--flag`/`-x`/`--flag=value`, parsed anywhere in
the tail, `--` sentinel stops parsing) and `kv` (bare `key=value`, no dashes)
— both optional and composable on the same route.

`PATH`/`DIR`/`FILE` expand `~`, `$VAR`, `${VAR}` and `%VAR%`, and a leading **named root**
(`$REPOS_DIR`, `${NVIM_CONFIG_DIR}`, a registered or `extra` root — see
[`lib.nvim.fs.roots`](../../lua/lib/nvim/fs/roots/README.md)) is resolved by the registry, also where no real
environment variable exists. Completion hands candidates back in the spelling the user typed (`$NAME/…`), and a
bare `$REP<Tab>` completes the root names.

```lua
{ path = {}, args = { { name = "old", type = "STRING" }, { name = "new", type = "STRING" } },
  flags = { { name = "dry", bool = true }, { name = "engine", type = "STRING", enum = { "fzf", "telescope" } } },
  run = function(ctx) require("replacer").run(ctx.args.old, ctx.args.new, ctx.flags) end }
```

### The handler context (`ctx`)

Every route handler receives one `ctx` table: `ctx.args`/`ctx.pos` (coerced
positionals), `ctx.flags`, `ctx.kv`, `ctx.rest`, `ctx.path` (the matched
route), `ctx.bang`, `ctx.range` (`{ line1, line2, count, range, mode, col1,
col2 }` — `mode`/`col1`/`col2` filled in whenever a real range was given, so a
handler can tell charwise/linewise/blockwise Visual selections apart), and
`ctx.raw` (the untouched nvim callback args).

`:Verb!` is for the routes with `bang = true`. The others do not run with it and
say so, unless the spec sets `bang` for the whole verb.

### Buffer-local and count-prefixed commands

`spec.buffer = true` (or an explicit bufnr) registers via
`nvim_buf_create_user_command` instead of the global table — typically wired
from a `FileType` autocmd. `spec.count = 0` (or a route's own `route.count`)
accepts a `:N Verb` count prefix, exposed as `ctx.range.count`.

### Documentation generation

The same route tree that drives dispatch and completion also generates docs,
so the two can never drift apart.

```lua
handle:document()                 -- one verb -> docs/BINDINGS/Usercmds.md
composer.document()               -- every registered verb -> default path
```

`composer.setup({ docs = { path = "...", mode = "section" } })` updates a
delimited block inside a larger hand-written file instead of overwriting it
whole (`mode = "replace"`, the default).

### Health checks per route

A route's `run` may be a module path string, required lazily on first
dispatch — so a broken module stays invisible until someone actually runs
that subcommand. `handle:check()` / `composer.check_all()` resolve every
route up front instead, and a route may declare its own `check` for anything
composer can't infer (an external CLI, a config file).

```lua
require("lib.nvim.bindings.usercmd.composer").checkhealth("Replace")  -- from your plugin's own health.lua
composer.notify_check_all()  -- notification-based alternative, no health.lua needed
```

## Defensive autocommands

Standardized autocommand creation on top of `nvim_create_autocmd` — automatic
augroup lookup/caching, a `pcall`-wrapped callback, and event/pattern
normalization so a plugin's own config can safely pass through user overrides.

- **Module:** `lib.nvim.bindings.autocmd` (`create`, `group`, `get_augroup`,
  `norm_events`, `norm_pattern`, `write_guard`, `on_modified`)

```lua
local autocmd = require("lib.nvim.bindings.autocmd")
autocmd.create("BufWritePost", function(args) print("wrote", args.file) end, {
  group = "my-plugin", pattern = "*.lua",
})
```

An error inside the callback is reported via `lib.nvim.notify` (tagged
`[lib.nvim.bindings.autocmd]`) instead of aborting whatever fired the event.
`opts.buffer` and `opts.pattern` are mutually exclusive, matching the
underlying API — passing `buffer` routes to buffer-local scoping and
`pattern` is ignored, rather than silently downgrading to a global `"*"`.
`autocmd.group(name, clear)` and `autocmd.get_augroup(name, opts)` are two
independently-memoized caches; `autocmd.augroup.create.clear(name)` is a
third, always-unconditional one-off.

## Autocmd dispatcher

One autocmd, many handlers — a generic dispatcher factory (plus a `FileType`
convenience wrapper) for plugins that would otherwise hand-roll N separate
`FileType`/event autocmds, each with its own guard and lazy `require`.

- **Module:** `lib.nvim.bindings.autocmd.dispatcher` (`new`), `dispatcher.filetype`
  (`new`)

```lua
local dispatcher = require("lib.nvim.bindings.autocmd.dispatcher")

local ft = dispatcher.filetype.new({ group = "MyFiletypeDispatcher" })
ft.register("lua", { load = function() require("lsp.languages.scripting.lua") end,
  priority = 10, once = true })
ft.register("noice*", { load = function() require("noice_setup") end })  -- glob key
ft.attach()
```

Buys three things a plain `FileType` autocmd doesn't: **uniform lazy
loading** (`load` is only `require`d once its key actually matches),
**deterministic ordering** via `priority` (native autocmds fire in
registration order, effectively arbitrary across plugins), and **per-buffer
`once`** (`nvim_create_autocmd`'s own `once` is once-globally, not
once-per-buffer). It is deliberately **not** a performance win over plain
autocmds for the common case — one autocmd firing for every event and
matching in Lua does *more* work than native per-pattern dispatch for a
buffer with no registered handlers; the win is uniformity and the two
capabilities above, not raw speed. See
[`lua/lib/nvim/bindings/autocmd/dispatcher/README.md`](../../lua/lib/nvim/bindings/autocmd/dispatcher/README.md)
for the full reference, including key-list registrations, glob matching, and
why two registrations that happen to share one loader still get independent
`once` tracking.

## Keymap wrapper

A `vim.keymap.set` wrapper with sane defaults and defensive validation —
`require("lib.nvim.bindings.keymap")` returns the callable directly (the module *is* a
function, not a table to index into).

- **Module:** `lib.nvim.bindings.keymap`
- **Config:** defaults — `opts.noremap = true`, `opts.silent = true`,
  `opts.desc = ""`; `opts.buffer = true` normalizes to `0`

```lua
local map = require("lib.nvim.bindings.keymap")
map("n", "<leader>x", function() end, {}, "Do a thing")
```

On validation failure `vim.keymap.set` is never called — every failing field
is reported, plus the real caller's call site (not this wrapper's), so the
error message points at the actual bug.

## Native `.`-repeat wiring

Wires a function through `operatorfunc` so it repeats with a plain `.`, with
no `vim-repeat` dependency.

- **Module:** `lib.nvim.dotrepeat` (`run`, `repeatable`)

```lua
local dotrepeat = require("lib.nvim.dotrepeat")
vim.keymap.set("n", "gx", dotrepeat.repeatable(function() do_the_thing() end))
```

## Debounce primitives

A generic debounce built on the editor's own timer, plus a buffer-scoped
variant with one independent timer per buffer and automatic cleanup.

- **Module:** `lib.nvim.debounce` (`new`, `new_with_counter`),
  `lib.nvim.debounce.buffer` (`new`)

```lua
local debounce = require("lib.nvim.debounce")
local d = debounce.new(function() reindex() end, 200)
d.call()   -- coalesces rapid-fire calls into one after 200ms of quiet
```

`debounce.buffer.new` auto-arms a cleanup autocmd (`BufDelete`/`BufWipeout`
by default) so a per-buffer timer never outlives its buffer, and supports an
`adaptive` delay that scales with buffer size.
