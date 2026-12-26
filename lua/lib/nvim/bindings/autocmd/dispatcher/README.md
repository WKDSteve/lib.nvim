# `lib.nvim.bindings.autocmd.dispatcher`

One autocmd, many handlers — a generic, event-agnostic dispatcher factory,
plus a `FileType` convenience wrapper on top.

This README covers the full reasoning, including why this is **not** a
performance win over plain autocmds for the common case — by default it
genuinely does more work per event than native dispatch (passing a shared
[`pattern`](#keeping-the-miss-in-c-pattern) removes that), and the real
reasons to reach for it anyway (uniform lazy-loading, deterministic `priority`
ordering, per-buffer `once`).

## What it costs — measured

The paragraph above says this does more work per event than native dispatch.
Here is how much, so the decision is a number and not a feeling.

**Caveat first:** one machine (Windows 11, LuaJIT, Neovim run with `--clean`),
one synthetic benchmark, 2000 events per sample, median of 5 runs. Treat the
*shape* as the finding and the absolute microseconds as indicative. The script
is `docs/ROADMAP/tools/autocmd_dispatch_bench.lua` in the author's config repo;
it is short enough to re-run wherever it matters.

Two cases differ, and only one of them matters:

- **hit** — the event carries a key that has handlers. Both variants must run
  them.
- **miss** — the event carries a key that has none. A native autocmd with a
  `pattern` is filtered in C and never enters Lua; this dispatcher always does.

| handlers | native hit | dispatcher hit | native **miss** | dispatcher **miss** |
| ---: | ---: | ---: | ---: | ---: |
| 1  | 32.9 µs | 31.1 µs | **0.9 µs** | **30.9 µs** |
| 5  | 31.4 µs | 29.2 µs | 2.0 µs | 29.5 µs |
| 20 | 40.0 µs | 30.1 µs | 6.3 µs | 30.0 µs |
| 50 | 52.6 µs | 32.3 µs | 14.0 µs | 30.0 µs |

### The control measurement, which is the actual finding

Read alone, "33× slower on a miss" sounds like this module is expensive. It is
not. The same benchmark, with no dispatcher involved at all:

| | per event |
| --- | ---: |
| no autocmd registered | 0.23 µs |
| 1 autocmd, pattern does **not** match (filtered in C) | 0.96 µs |
| 1 autocmd, **empty** Lua callback runs | **29.0 µs** |

Entering Lua costs ~29 µs. That is the entire difference. The dispatcher's own
work — one `key(ev)` call, one cached table lookup, an early return — is the
0.9 µs between 29.0 and 30.9.

So the accurate statement is not "the dispatcher is slow". It is: **a native
autocmd that does not match never enters Lua, and this one always does.**

### Reading the table

- **Misses cost a flat ~30 µs**, whatever the handler count. Native costs
  ~0.3 µs per *registered* autocmd on that event, so the two meet at roughly
  100 autocmds on one event.
- **Hits are a wash below ~20 handlers**, and the dispatcher pulls ahead above
  that: Neovim pays its ~29 µs Lua entry once either way, but native also walks
  and pattern-checks every registered autocmd.

### Is 30 µs a problem?

For anything firing at human speed — `BufEnter`, `FileType`, `BufWritePost` —
no, by orders of magnitude. Fifty buffer switches a minute with ten handlers
costs about 1.4 ms *per minute*.

For continuously firing events — `CursorMoved`, `TextChangedI` — the cost is
paid unconditionally where native pays almost nothing. Even there the arithmetic
stays small: 200 events per second, a rate you only reach by holding a key down,
is 6 ms/s, i.e. well under one percent. An editor is not a game loop, and there
is no frame budget to blow.

The conclusion the author drew, and it is a judgement rather than a
measurement: the flat cost is small enough that it should not decide anything.
Choose this module for what it actually gives you — deterministic ordering,
uniform lazy-loading, per-buffer `once` — and not against it for a number you
will never perceive.

### Keeping the miss in C: `pattern`

Everything above describes the default, `pattern = "*"`: the dispatcher fires for
every occurrence of the event and does the matching in Lua. If **every handler of
one dispatcher shares a pattern**, pass it:

```lua
dispatcher.new({
  event = "BufEnter",
  group = "MyFeature",
  pattern = { "*.md", "*.markdown" },   -- filtered by Neovim, in C
  key = function(ev) return ev.match end,
})
```

`pattern` goes straight to the underlying autocmd, so an event that does not match
never enters Lua — the miss becomes a native miss again. Same benchmark, rerun
with a third variant (`scripts/bench_dispatcher.lua`, `disp+pat`; another machine
than the table at the top, so compare the columns with each other, not with that
table):

| handlers | native **miss** | dispatcher miss | dispatcher + `pattern` miss |
| ---: | ---: | ---: | ---: |
| 1  | 1.8 µs  | 51.0 µs | **1.7 µs** |
| 5  | 4.0 µs  | 49.5 µs | **1.7 µs** |
| 20 | 10.2 µs | 50.5 µs | **1.6 µs** |
| 50 | 26.3 µs | 51.3 µs | **1.5 µs** |

Hits are unchanged: the dispatcher's own hit numbers and the `pattern` ones are the
same within noise. The `pattern` miss even stays flat as handlers are added, where
the native miss grows with them, because the pattern is checked once per dispatcher
rather than once per native autocmd.

Two limits. It only works when the pattern is the same for all handlers — a
dispatcher whose handlers differ in *which* buffers they care about has to keep
`"*"` and decide in `key`, as `filetree.nvim` does. And `pattern` is the event's
own native pattern (a filetype for `FileType`, a file name for `BufEnter`, a user
event name for `User`); it does not replace `key`, which still runs on every hit and
is what handlers register against. `dispatch = false` (below) honours it too.

## Usage

```lua
local dispatcher = require("lib.nvim.bindings.autocmd.dispatcher")

local ft = dispatcher.new({
  event = "FileType",
  group = "MyFiletypeDispatcher",
  key = function(ev) return ev.match end,
})

ft.register("lua", {
  load = function() require("lsp.languages.scripting.lua") end,
  priority = 10,
  once = true,          -- per buffer, not once-globally
})

ft.register({ "c", "cpp" }, { load = function() require("lsp.languages.systems.c") end })
ft.register("noice*", { load = function() require("noice_setup") end })  -- glob key

-- A handler can also be a plain function, called directly with ctx:
ft.register("markdown", function(ctx)
  vim.notify("opened a markdown buffer: " .. ctx.buf)
end)

ft.attach()    -- creates the underlying autocmd; idempotent
ft.stats()     -- { total_keys, total_handlers, keys, attached, mode, autocmds, cached_keys }
ft.handlers()  -- every registration, by priority then first key, with desc and call site
ft.detach()    -- removes it; idempotent, registry survives for a later attach()
```

## Turning it off: `dispatch = false`

```lua
-- per dispatcher, decided by its author
dispatcher.new({ …, dispatch = false })

-- or globally, for a whole session
vim.g.lib_nvim_autocmd_dispatch = false
require("lib.nvim.bindings.autocmd.dispatcher").reattach_all()
```

Bypass mode builds **one plain autocmd per handler** instead of one for all of
them. Everything else is unchanged: the same `key` function runs, the same
globs match, `once` is still per buffer, `unregister(owner)` still works, and
handlers still receive the same `ctx`.

Two reasons it exists:

- **An escape hatch.** A dispatcher makes N features share one object. Before
  this, undoing that meant editing all N call sites. Now it is a flag.
- **Checking the claim.** The cost table at the top of this file is one
  machine and one synthetic benchmark. An argument you cannot re-measure in
  your own config is one you have to take on faith — so re-measure it:
  `nvim --clean -u NONE -c "set rtp+=." -l scripts/bench_dispatcher.lua` from
  the repo root reproduces the hit/miss table above at 1/5/20/50 handlers,
  plus the control that isolates how much of the cost is "entering Lua at
  all" versus the dispatcher's own matching.

The mode is resolved at `attach()`, not at `new()`, so `detach()` → flip →
`attach()` switches a live dispatcher. `reattach_all()` does that for every
dispatcher that is currently attached — dispatchers you had deliberately
detached stay detached. `stats()` and `registry()` report `mode`, and
`stats().autocmds` how many autocmds are actually behind the handlers.

### Where bypass is not a perfect A/B

It reproduces the *shape* this module replaced — N autocmds, each doing its own
key work — but not byte-for-byte. Three differences, all of which matter more
for "am I measuring the same program" than for day-to-day use:

| | dispatch | bypass |
| --- | --- | --- |
| `opts.context` | built once per event | built once per *matching handler* |
| `priority` | honoured on every dispatch | honoured at `attach()`; anything registered later lands last regardless |
| events | one autocmd on the dispatcher's event list | every handler on the **whole** event list, even if its keys only name one event |

The last one is why a bypass measurement is a slight over-estimate of the
pre-dispatcher world: before, a feature listened only to the events it cared
about. Everything the callers here depend on is asserted in both modes from one
suite in `TESTS/autocmd_dispatcher_spec.lua` — a second code path nobody
exercises rots.

## `owner`, and why a shared dispatcher needs it

```lua
ft.register("lua", { load = fn, owner = "my_feature", desc = "what it does" })
ft.unregister("my_feature")   -- returns how many registrations it dropped
```

A plain autocmd is un-registered by re-creating its augroup with
`clear = true`, and that is exactly what an idempotent `setup()` relies on:
tear down, set up again, still one handler. Hand the same handler to a
*shared* dispatcher a second time and it runs twice per event — and there is
no way back short of `detach()`, which takes every other feature's handlers
down with it.

So anything with a setup/teardown cycle must pass `owner` and call
`unregister(owner)` before re-registering. `unregister` also forgets the
`once`-per-buffer bookkeeping for the handlers it drops, so a re-registered
owner starts clean instead of inheriting "already ran" from the cycle before.

Both `unregister()` and `register()` are safe to call from inside a handler,
and behave as native autocmds do there: a handler removed while an event is
being dispatched does not run in that event, and one added meanwhile waits for
the next. Dispatch mode walks a snapshot of its handler list, so it marks a
dropped registration dead rather than trust the snapshot. (Before that it ran a
just-unregistered handler once more; bypass mode never did, since Neovim skips
a deleted autocmd itself.)

## `desc`, and the documentation this would otherwise cost

A dispatcher collapses N handlers into **one** autocmd. That means
`lib.nvim.bindings.autocmd`'s registry — and therefore the generated
`bindings/autocmd/*.md` — can only ever show a single row for it. Left at
that, a page would claim one listener on `BufEnter` for a plugin where ten
features are listening: the same failure the generator exists to prevent, one
level down.

So `dispatcher.registry()` reports every dispatcher with its handler list, and
`docs` renders a **Dispatched handlers** table underneath the record table —
key, `desc`, priority, `once`, and the file:line of the `register()` call.
Give every handler a `desc`; it is that table's "What" column.

`opts.name` is what the dispatcher is called there (default: `opts.group`).

## The `FileType` wrapper

`dispatcher.filetype.new(opts?)` is sugar for the snippet above: it pre-fills
`event = "FileType"` and `key = function(ev) return ev.match end`, and
defaults `context` to a `lib.nvim.buffer.context` snapshot of the triggering
buffer (override via `opts.context`):

```lua
local ft = require("lib.nvim.bindings.autocmd.dispatcher").filetype.new({ group = "MyDispatcher" })

ft.register("lua", function(ctx)
  -- ctx.context is a Lib.Buffer.Context.Ctx — filetype/buftype/modifiable/...
  if ctx.context:is_normal() then
    require("lsp.languages.scripting.lua")
  end
end)

ft.attach()
```

## Handler shape

- **A plain function** `fun(ctx)` — called directly on match.
- **A table** `{ load = fun(ctx), priority?, once?, owner?, desc? }` — `load`
  is required and is called like a plain handler, on every match (once per
  buffer with `once = true`). Typical use is
  `load = function() require("some.module") end`, where the module's own
  top-level code does the real work as a side effect of the first `require`;
  Lua caches the module, so later calls do nothing.

Both shapes receive one `ctx` table: `{ ev, buf, key, context }` — `ev` is
the raw autocmd args, `key` is the concrete value that matched (e.g. the
resolved filetype, useful when a handler is registered under a glob),
`context` is `opts.context(ev)`'s result or `nil` if no `context` was given.

## Keys

A key is either an **exact string** (fast-path equality) or a **glob**
containing `*` (`"noice*"`), matched against the concrete key `opts.key(ev)`
produces for each event. `register()` accepts one key or a list of keys —
one handler registered under `{ "c", "cpp" }` is one registration (shares
one `once` slot across both filetypes); two separate `register()` calls that
happen to close over the same `load` function are two independent
registrations with independent `once` tracking, even though the closures are
identical — this is the fix for a real bug found in the nvim-config
prototype this module is based on (keying `once` by `tostring(load)` there
silently merges two handlers that share a loader).

Every key must be a string (the empty string is fine: it is what a buffer with
no filetype resolves to). `register()` refuses anything else on the spot —
`key #2 must be a string, got boolean` — instead of accepting it. A non-string
key used to be taken silently and then threw on the first event that reached
resolution, and on every event after: it took the **whole dispatcher** down, every
other handler under every other key, with an error from inside the module that
named nobody. The key list is copied at `register()`, so editing your own table
afterwards changes nothing.

## Ordering and `once`

Matched handlers for a given event run in ascending `priority` order (default
`0`), ties broken by registration order — sorted once when a key is first
resolved after a `register()` call, not re-sorted on every dispatch.

That resolved list is cached per concrete key, and the cache is bounded: at
most 256 keys per dispatcher, least recently used out first (`stats().cached_keys`
shows how many are held). For `FileType` that is far more than there are
filetypes. It matters for a `key` with an open-ended range — a file name, say —
where an unbounded cache would grow with every file ever opened; past 256 a
cold key just costs a re-resolve. A glob key is compiled to its Lua pattern
once, not on every event.

`once = true` runs a handler at most once **per buffer**, not once globally
(`nvim_create_autocmd`'s own `once` has no per-buffer equivalent). Tracked by
an explicit per-registration id, cleaned up on `BufWipeout` so the tracking
table doesn't grow unbounded across a long session.

## Errors

A throwing handler does not stop the others. Each handler runs in its
own `pcall`; a failure is reported through `lib.nvim.notify` — naming
the dispatcher, the handler's `owner`, the key and the `register()` call
site — and the rest of that event's handlers still run, as they would have
as separate autocmds. Bundling handlers must not quietly cost that
isolation. Both modes report the same way.

**Reports are muted per registration.** The same error text from the same
handler is shown once, then hidden until that handler next runs cleanly (a
failure after that is a new episode and is shown again). `detach()` starts a
new episode as well. Without the mute, isolation would turn one broken handler
on a hot event (`CursorMoved`, `TextChanged`) into a notification per event —
measured: 3 failing handlers over 200 events were 600 notifications. A
message that differs on every failure (one that embeds a buffer number, say)
is not the same text and is not muted.

A non-string error (`error({ code = 1 })`, `error(nil)`) is rendered with
`vim.inspect` (three levels deep) rather than as `table: 0x…`. Rendering is the
expensive part of reporting one — 1.2 ms for a 200-row object, and the mute
would throw the result away — so **all non-string errors of one registration
count as one episode**: only the first is rendered and shown, until the handler
next runs cleanly. (A handler that throws a different table each time is
therefore reported once, not once per shape; a handler that alternates with a
string error is reported at each change.) Measured on such a handler: 1674 µs
per failing event before, 139 µs after — what is left is building the object.

A report is at most 4096 bytes: a longer error text is cut, with the size of
what was cut appended. A handler's error can carry data it was handed (a
decode error that quotes a whole buffer), and one message of megabytes would
stall the UI and be held as the mute key.

Reporting cannot break the loop it protects. If the notifier itself throws — a
UI plugin that cannot open a window while the text is locked, say — the report
is retried from `vim.schedule` instead of being lost, and the handlers after
the failing one still run. (Before, that case skipped them in dispatch mode.)

`once` is consumed *before* the call, so a `once` handler that throws is not
retried on that buffer.

A throwing `opts.context` is different: it runs outside the per-handler
`pcall`, so it is not muted and is reported by
`lib.nvim.bindings.autocmd.create`'s own wrapper. In dispatch mode it is shared
and fails the whole event; in bypass mode it is built per handler and fails
only that handler.

## What this does not do

- **Not a performance optimization** over plain autocmds for the common
  case — see the top of this file.
- **Not auto-attach on require.** Nothing runs until `attach()` is called
  explicitly.
