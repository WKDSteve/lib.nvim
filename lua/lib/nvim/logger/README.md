# `lib.nvim.logger`

Structured logging, diagnostics and crash dumps — a richer sibling of
[`lib.nvim.notify`](../notify/README.md). One logging strategy every plugin can
adopt instead of hand-rolling its own. All cross-platform.

```lua
local log = require("lib.nvim.logger").new({ name = "myplugin" })

log.info("cache warm", { entries = 128, took_ms = 12 })
log.error("write failed", { path = p, err = err })
```

## What it adds over `notify`

| | `notify` | `logger` |
| --- | --- | --- |
| Prefixed `info/warn/error/debug` | ✓ | ✓ (via its notify sink, fast-event safe) |
| Structured context `{ key = val }` | ✗ | ✓ recorded per entry |
| In-memory history (bounded ring) | ✗ | ✓ `history` records |
| Persist to a file (JSONL) | ✗ | ✓ `file` sink |
| Dump on crash | ✗ | ✓ `guard`/`wrap` + `VimLeavePre` flush |
| Turn off with ~zero cost | ✗ | ✓ global/per-logger/level/tag switches |

`notify` is unchanged and still the right tool for a simple user-facing
message; `logger` composes it.

## Creating a logger

```lua
local log = require("lib.nvim.logger").new({
  name         = "myplugin",  -- scope / prefix
  level        = "debug",     -- min level to RECORD (default "debug")
  notify_level = "warn",      -- min level to also vim.notify (default "warn")
  file         = nil,         -- nil = stdpath default, false = off, string = path
  capture      = true,        -- flush ring on VimLeavePre (default true)
  history      = 200,         -- ring-buffer size
  redact       = { "token" }, -- context keys to scrub before any sink
  max_depth    = 8,           -- nesting levels kept in `ctx` (default 8)
  max_items    = 200,         -- entries kept per table in `ctx` (default 200)
})
```

`max_depth`/`max_items` are this logger's defaults; a single call can override
them where it knows it is dumping something wide:

```lua
log.info("workspace", { files = huge_list }, { max_items = 20 })
```

Levels accept a number (`vim.log.levels`) or a name: `"trace"`, `"debug"`,
`"info"`, `"warn"`, `"error"`, `"off"`.

## Logging

```lua
log.info("cache warm", { entries = 128 })
log.debug("state", function() return expensive() end)  -- thunk: only runs when active
log.warn("tagged", { x = 1 }, { tags = { "net" } })    -- per-call opts
log.error("boom", { err = e })                          -- durable immediately

-- extras
log.once("startup", "info", "initialised")   -- log a key at most once
local stop = log.timer("index build"); stop({ files = 42 })  -- logs elapsed ms
log.assert(cond, "must hold", ctx)            -- log + raise on falsy
```

`log.<level>(msg, ctx?, opts?)`. `ctx` is a table or a function returning one
(deferred until after the level gate). `opts`: `tags`, `to` (per-call file
override), `notify` (force/suppress the notify for this call).

## Switches — turn logging off with de-facto zero cost

```lua
local L = require("lib.nvim.logger")

L.set_enabled(false)        -- global master switch (one comparison when off)
L.set_level("warn")         -- global min-level override; nil clears
L.disable_tag("net")        -- drop records carrying tag "net"
L.only_tags({ "cache" })    -- whitelist mode; nil clears

log.set_enabled(false)      -- per-logger
log.set_level("error")
```

The master switch is checked first in the hot path, so a disabled logger does a
single boolean check and returns — leave debug logging in shipped code.

## Crash capture

Neovim has no global uncaught-error hook, so capture combines three mechanisms
(see [`../../../../doc/lib.nvim-logger.txt`](../../../../doc/lib.nvim-logger.txt)):

```lua
-- 1) synchronous writes -> every record is durable immediately, fast events included
-- 2) guard/wrap: log a traceback + flush, then re-raise (guard) or swallow (wrap)
vim.keymap.set("n", "<leader>x", log.guard(function() risky() end))
M.run = log.wrap(M.run, "run")
-- 3) VimLeavePre flush (automatic when capture=true and a file sink is set)
```

A record logged in a fast event is written there and then as well, in the order
of the calls; nothing is queued for the main loop.

The `VimLeavePre` hook is registered by the first record, not by `new()`. A
first record that arrives from a fast event (a `vim.uv` timer, a `vim.system`
exit callback) does not throw for it: the hook is registered from the main loop
right after.

`log.snapshot()` / `log.clear()` read and empty the ring buffer. `log.flush()`
appends the whole ring to the file sink. Records are already written there one
by one, so after a flush (also the one of `guard`, `wrap`, `assert`,
`VimLeavePre` and `:LibLogger dump`) the file holds the ringed lines twice.

`log.flush()` (also run by `guard`/`wrap`/`assert`, on `VimLeavePre` and by
`:LibLogger dump`) appends the records of the ring that the logger's file does
not hold yet, so a record stands in the file once: one whose write failed or
one sent elsewhere with `to`,
and all of the ring after the file was rotated, deleted or renamed. It reads
the file to know this, from its end.

## Counters and extra sinks

```lua
log.count("cache_miss")     -- increment and return a named tally (integer)
log.counters()              -- table<string, integer>: snapshot of every tally

log.add_sink(function(record)
  -- route records somewhere this module doesn't know about: a status line,
  -- a health check, a test harness. Errors inside are pcall-contained, so
  -- one bad sink cannot break logging for the rest.
end)
```

`count`/`counters` are for something that happens too often to log on every
occurrence (a cache miss, a retry) — bump a tally and read the total once,
rather than writing a ring/notify/file record per event.

`require("lib.nvim.logger").loggers()` returns every live logger instance
(for `:checkhealth`-style inspectors).

## File sink

Appends JSONL (one JSON object per line). Default:
`stdpath("log")/lib-logger/<name>.jsonl`. Context is sanitized before encoding
(functions/userdata stringified, cycles broken, depth/width capped per
`max_depth`/`max_items`, redacted keys scrubbed).

## `:LibLogger` command

Installed shortly after the first `logger.new()` (scheduled, so merely requiring a module that creates a logger registers nothing; `require("lib.nvim.logger").install_command()` installs it at once):

```
:LibLogger show [n]   recent records in a float
:LibLogger on|off     global enable / disable
:LibLogger level <l>  set global min level
:LibLogger dump       bring every logger's file up to its ring
:LibLogger clear      empty every ring buffer
:LibLogger tags       show disabled / whitelisted tags
```
