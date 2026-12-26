# `lib.nvim.bindings.autocmd`

Standardized autocommand creation on top of `vim.api.nvim_create_autocmd` —
automatic augroup handling, a defensive callback wrapper, and event/pattern
normalization helpers.

### The count in the generated header

A generated file says how many autocmds the repository creates *without* going
through this module, because those cannot appear in the table and a reader who
is not told assumes the table is the whole list. That count is a static scan —
those call sites leave no runtime trace, which is precisely the problem with
them.

Two things it does *not* count, both learned from being wrong about them:

- **String literals and comments.** `debugging.nvim` names
  `nvim_create_autocmd` thirteen times and creates none; it is a module that
  *scans* for them. A plain substring count named the two cleanest repositories
  as the two worst offenders.
- **Lines marked `lib-docs: fallback`** (on the line or the one above it). The
  soft-dependency pattern — prefer this module, fall back to `vim.api` when lib
  is not installed — has a native call site that is *correct*. Mark it and it
  stops being reported:

  ```lua
  -- lib-docs: fallback
  vim.api.nvim_create_autocmd(event, opts)
  ```

It does not require a call parenthesis, so `local au = vim.api.nvim_create_autocmd`
is counted once rather than missed.

## Usage

```lua
local autocmd = require("lib.nvim.bindings.autocmd")

autocmd.create("BufWritePost", function(args)
  print("wrote", args.file)
end, {
  group = "my-plugin",   -- string: looked up/created via autocmd.group()
  pattern = "*.lua",
  once = false,
  nested = false,
})
```

`create`'s callback is wrapped in `pcall`; an error inside it is reported via
`require("lib.nvim.notify")` (tagged `[lib.nvim.bindings.autocmd]`) instead of
aborting whatever fired the autocmd. `opts.desc` defaults to `""` when omitted.

Pass `raw = true` to install the callback unwrapped. That is for a callback that
returns `true` to delete its own autocmd: wrapped, the return value is discarded
and it fires forever. It used to be a reason to call `nvim_create_autocmd`
directly, which cost the call site its record and its row in the generated table.
`raw` keeps the record and gives up only the wrapper.

`raw` does **not** let a `BufWritePre` callback cancel the write. The `error()` is
shown, but a typed `:w` or `:wq` writes the file all the same; only a write inside
a `pcall` (`pcall(vim.cmd, "write")`) stops, so a test can hide it. Use
[`write_guard`](#cancel-a-write--write_guard).

`delete(id)` removes an autocmd **and** forgets its record.
`vim.api.nvim_del_autocmd` alone leaves the record behind, so the generated
table goes on listing something that no longer fires — the precise failure this
registry exists to prevent. Clearing an augroup through `group(name, true)`
already forgets its records; this is the same guarantee for one autocmd by id.

`record = false` skips the record. It is for the throwaway autocmds of something
short-lived that is created over and over, such as a popup's per-window
lifecycle hooks (the keymap wrapper has the same option): the group name carries
the window id, so it is new each time and never asked for again, and the record
would outlive the autocmd for good, because `delete(id)` and `group(name, true)`
are the only things that drop one. Leave it on for anything that belongs in the
generated table. It is deliberately not automatic for `once` autocmds: one that
already fired still belongs in the table describing what a plugin registers.

`opts.src` overrides the recorded `file:line`. It exists for wrappers that
create an autocmd on someone else's behalf: the recorded site is derived from
the call stack, so without it a wrapper's autocmds are all attributed to the
wrapper. `docs.write()` filters records by source, so that is not cosmetic —
the owning plugin's page would omit them. (A wrapper that can `return
autocmd.create(...)` as a tail call needs nothing: Lua drops the frame and the
caller is found on its own.)

`pattern` and `buffer` are mutually exclusive in the underlying API — passing
`opts.buffer` here routes to buffer-local scoping and `opts.pattern` is
ignored, rather than both being merged (which would silently downgrade a
buffer-local request to a global `pattern = "*"`).

## Cancel a write — `write_guard`

```lua
autocmd.write_guard(function(args)
  if vim.api.nvim_buf_line_count(args.buf) == 1 then
    return "the buffer is empty"   -- the reason: shown, and the file stays as it is
  end
  return true                      -- go on (as does returning nothing)
end, { group = "my-plugin", pattern = "*.lua", desc = "No empty modules" })
```

`false` and an error in the function refuse as well. `args` has `buf`, `file`,
`match` and `event`. The autocmd is recorded like any other; the options are those
of `create`, without `raw`. It works through Vimscript's `interrupt()`, which cancels
`:w`, `:wq`, `:silent! w` (a `throw` does not) and a write from Lua, whose error
names the reason. `:wall` ends at the first buffer that is refused, and keys typed
ahead are dropped. `:noautocmd w` gets past it. A guard stays in force when lib.nvim
is reloaded, and registering it again after that replaces it.

## `'modified'` changes

```lua
autocmd.on_modified(function(args)
  vim.schedule(redraw)  -- args.buf is the buffer whose flag changed
end, { group = "my-plugin" })
```

Neovim 0.13 removed `BufModifiedSet`. `on_modified` registers it where it still
exists and `OptionSet modified` where it does not, and fills `args.buf` in both
cases. Neither event fires at the moment of the change, only when Neovim next gets
to it, so a test has to wait for it. `opts.buffer` and `opts.pattern` are not
supported.

## Augroup management

```lua
autocmd.group("my-plugin")            -- create/lookup, no clearing
autocmd.group("my-plugin", true)      -- create/lookup, clear = true

autocmd.get_augroup("save", { prefix = "my-plugin", clear = true })
-- creates/looks up augroup "my-plugin.save"
```

Groups you delete yourself (`nvim_del_augroup_by_id`, e.g. a popup's per-window group) need no
extra call: once the id caches hold more than 64 entries (twice the live count after a prune), the next
new group drops the entries of groups Neovim no longer knows.

`group(name, clear)` and `get_augroup(name, opts)` are two independent
caches (`groups` vs. an internal `cache` table, keyed differently — plain
name vs. `prefix.name`) — each memoizes by its own key so repeated calls with
the same name return the same augroup id without recreating it.

`autocmd.augroup` (from [`augroup.lua`](augroup.lua)) is a third, unrelated
one-off: `autocmd.augroup.create.clear(name)` is shorthand for
`autocmd.get_augroup(name, { clear = true })`, so it shares that cache and adds no
prefix.

## What fires when — `registered()` / `by_event()`

Every autocmd created through `create()` is recorded, so a plugin never has
to maintain its own list of "what fires when":

```lua
local au = require("lib.nvim.bindings.autocmd")

au.registered()                          -- every record, creation order
au.registered({ event = "BufWritePost" })
au.registered({ group = "filetree_preview" })
au.by_event()                            -- grouped: { FileType = { … }, … }
```

Each record carries `events`, `group`, `pattern`/`buffer`, `desc`, `once` and
`src` — the `file:line` of the call site, because "something re-highlights on
CursorMoved" is only half an answer; the other half is which file to open.

Recorded rather than catalogued by hand, because a hand-written mirror
drifts: filetree's claimed fourteen entries against forty-six real
registrations, and nothing anywhere said so. Clearing an augroup
(`group(name, true)`) drops that group's records with it, so a re-`setup()`
does not make the list grow.

## Writing it into `bindings/` — `docs.write()`

If you want the overview as files in the repo rather than a runtime call —
"everything the plugin binds lives under `bindings/`" — `docs` renders the
registry as markdown, one file per event family:

```lua
require("lib.nvim.bindings.autocmd").docs.write()
```

That is the whole call. Everything is inferred, and one of the guesses is
better than what you would write by hand:

| | inferred from |
| --- | --- |
| `root` | the caller's own source path (`…/lua/…` → the directory holding `lua/`), else cwd |
| `dir` | `<root>/lua/<plugin>/bindings/autocmd` |
| `filter` | records whose **source file** lies inside `root` |
| `note` | omitted; the header already states the snapshot caveat |

The filter is the interesting one. The obvious hand-written version tests the
augroup name (`r.group:match("^myplugin")`) and is quietly wrong for every
group that does not follow that convention — and nothing tells you, the rows
are simply missing. "Was this autocmd created from a file in this repo" is the
actual question and does not care what the groups are called.

Pass a field only where the guess is wrong — a repo with several plugins under
`lua/`, or a note recording which configuration produced the run:

```lua
require("lib.nvim.bindings.autocmd").docs.write({
  note = "Generated with the default configuration.",
})
```

`docs.check()` compares against what is on disk without writing, for CI — a
generated file nobody verifies goes stale, which is the failure this whole
registry exists to end. Pass it the *same* opts as `write`, since `note` and
`root` are part of the rendered output. Its third value names generated pages
for which nothing is registered in this session; a hint, not drift, and nothing
is deleted.

`docs.create_usercmd()` registers `:LibAutocmdDocs` and
`:LibAutocmdDocsCheck`. Put that one line in **your own config**, not in a
plugin: it is a tool for whoever is editing the repo, and a plugin shipping it
would put an identical command in every user's editor. Then, sitting in the
repo with the plugin loaded, the whole workflow is `:LibAutocmdDocs`.

### Writing every repo at once — `docs.write_all()`

`docs.write()` writes one repository (the caller's own, by default).
`docs.write_all(opts?)` does the same for **every** repository that has
registered something in this Neovim session — useful from a top-level dev
config that has loaded several of these plugins at once, rather than
switching into each repo and calling `docs.write()` there.

```lua
require("lib.nvim.bindings.autocmd").docs.write_all()
require("lib.nvim.bindings.autocmd").docs.write_all({ under = "~/repos", dry_run = true })
```

The set of repositories comes from the records themselves — each one knows
the file it was created from — not from scanning a directory. A directory
scan would find repositories that are installed but never loaded, and
writing their docs would produce an empty or truncated file where a correct
one already sits; a plugin that did not load simply does not appear, which
is the correct outcome. For the same reason this is not a substitute for
running it per repo: a lazy-loaded plugin whose trigger has not fired yet
has registered nothing — load what you want documented first.

`opts.under` scopes the result to repositories under one directory (without
it, every repo that registered anything — including plugins you did not
write). `opts.note` is passed through to every repo's header. `opts.dry_run`
reports what would be written (`Lib.Autocmd.Docs.AllResult[]`, one entry per
repository, sorted by repository path) without touching disk.

Markdown, not Lua: a `.lua` file that is really a listing pretends to be code
that runs, and the next reader goes looking for its callers.

**Never call this from `setup()`.** Writing files is a side effect a plugin
should not perform unasked, and the directory it would write into is the
*installed* plugin directory — your own repo while developing, somebody else's
plugin-manager-owned tree in every other case. Put it behind a command of your
own, or run it from CI.

## Normalization helpers

```lua
autocmd.norm_events(user_events, { "BufEnter" })
-- returns user_events if it's a non-empty table, else the fallback

autocmd.norm_pattern(nil)     --> "*"
autocmd.norm_pattern("*.md")  --> "*.md"
```

Useful when a plugin's own config lets a user override `events`/`pattern`
but needs a guaranteed-valid value to hand to `nvim_create_autocmd`.
