# lib.nvim.pick.core

---

## Overview

The part of a picker that needs no window: take a query apart, match it against
a list, keep the best rows in order, and do all of it in slices so that typing
stays smooth on a list of 100 000 items. Nothing below this module calls
`vim.api`; the prompt, the list window and the preview belong to whoever draws
(the native engine of pickers.nvim, a filter line of a tree, a headless script).

* **the query syntax is fzf's** extended search mode, quirks included
* **scores and order are fzf's** (v0.73.1, `--scheme=default` and
  `--scheme=path`): the spec holds both against what the real program answers
* **only the rows that are drawn cost a trace back**: a run computes scores;
  where a match sits is asked per visible row (`positions`)
* **the best K, not a full sort**: a bounded heap, ordered when it is read
* **one time budget per tick**, shared by every open list

Types: [`@types/init.lua`](@types/init.lua).

---

## API

```lua
local core = require("lib.nvim.pick.core")

-- a list that is filtered while the user types
local s
s = core.new({
  scheme = "path",                    -- rank like `fzf --scheme=path`
  location = true,                    -- `init.lua:12` names a line
  fields = { ext = function(path) return path:match("%.(%w+)$") end },
  on_update = function(info)          -- rows changed, or the run is over
    draw(s:rows(1, 40), info.matched, info.total, info.done)
  end,
})
s:set_items(paths)                    -- or s:append(batch) while a finder streams
s:set_query("lib nvim 'pick ext:lua")

local items, idx = s:rows(1, 40)      -- best first; idx are indices into the list
local marks = s:positions(idx[1])     -- { text = { { from, to }, ... }, ext = ... }
local place = s:query().location      -- { line = 12, col = 5 } or nil
s:close()

-- one answer, now (a list short enough to wait for)
local hits, hit_idx = core.filter(names, "^foo | bar$")
-- or with a time limit: `complete` is false when it ran out
local some, some_idx, complete = core.filter(names, "foo", { timeout_ms = 200 })

-- the parts
local q = core.parse("'pick lua$")            -- Lib.Pick.Core.Query
local m = core.matcher(q, { scheme = "path" })
local score, tie = m:match("lua/pick/init.lua")  -- nil: no match
```

### Session

| call | what it does |
| ---- | ------------ |
| `set_items(items)` | replace the list and start a run |
| `append(batch)` | add to the end; the run goes on to them (a finished one resumes). The table given to `set_items` is never appended to |
| `set_query(text)` | parse and start a run; the same search typed differently (a blank more, another line number) starts none |
| `rows(from?, to?)` | items and their indices, best first, as far as known by now. Default: the top-K (`limit`, 300). Asking further down orders more rows in slices; `on_update` says when they are there |
| `count()` | matched so far, total |
| `positions(idx)` | byte ranges of the match per field (`text` is the item's own text): 0-based, end exclusive, sorted and merged — ready for extmarks |
| `busy()` / `sync(timeout_ms?)` | whether a run is going / finish it now (false: out of time, a step failed, or called from a callback of the run) |
| `item(idx)`, `query()`, `close()` | a closed session takes nothing more: `append`, `set_items` and `set_query` do nothing, so a finder that still delivers fills nothing |

An item is told apart by its index in the session, never by its text. What is
matched is the item itself if it is a string, else `item.text`, or what
`opts.text(item)` answers (nil counts as an empty text). Only the first
`opts.max_text_len` bytes of it are searched, 4096 by default and cut between
characters: a longer line is a minified file or a dump, and searching all of
it costs time and memory in proportion. `max_text_len = 0` searches
everything.

`core.new` refuses an option it does not know (a misspelt `limit` is an
error, not a silent default) and a field called `text`.

`core.filter` runs to the end, however long that takes, and raises what a
`text`, `boost` or field raised. With `timeout_ms` it stops there and says so
in its third value.

Every change starts a run. Its first slice runs inside the call, so a short
list is filtered before the key that changed the query returns; the rest
follows in slices of `budget_ms` (6 ms by default) on the scheduler, with the
editor in between. A run that is overtaken by the next change just stops. A
query that can only narrow the previous one (a character more, a word more)
looks only at what that run found and at what it had not reached yet.

Order: score, then the tie-break of the scheme, then the order of the list.
With nothing typed, or only inverse terms, the order of the list stays.
`opts.boost(item)` is added to the score of a matching item (frecency); with
nothing typed it alone ranks.

### Query syntax

| typed | means |
| ----- | ----- |
| `abc` | the characters in this order, anywhere (fuzzy) |
| `'abc` | `abc` as one piece |
| `'abc'` | `abc` as a whole word |
| `^abc` / `abc$` / `^abc$` | starts with / ends with / is `abc` |
| `!abc` | does not hold `abc` as one piece (`!'abc`: not even fuzzily; `!^abc`, `!abc$`) |
| `a b` | both |
| `a \| b` | either |
| `a\ b` | `a b` with the blank |

A word with an upper-case letter minds the case, any other does not (smart
case, per word). A word typed without diacritics ignores them (`cafe` finds
`café`); one typed with them means them.

Two additions fzf does not have, both off unless asked for:

* **fields**: `name:abc` matches against `opts.fields.name(item)`, for the
  names given only; any other `word:` is text (`std::sort`, `http://…`).
  `name:!abc` and `!name:abc` negate.
* **`opts.location`**: a word that ends in `:12` or `:12:5` names a line and a
  column (`query.location`); the rest of the word is matched as usual, and a
  colon whose number is still being typed is not matched either.

### Scheduler

`core.scheduler()` is the one every session shares unless it is given its own
(`opts.scheduler`). `scheduler.new({ budget_ms, now, defer, on_error })` makes
another; `now` and `defer` are there so that a spec owns the clock. A task is
a function `step(over) -> done` that works until `over()` says its slice is up.

A `text`, `boost` or field of yours that raises ends the run it was called
in; the error is raised on the main loop, or handed to `on_error`. The session
stays usable; that run has no rows and the next change looks at every item
again. An `on_update` that raises is reported the same way, once per run, and
the run goes on.

Two rules for whoever calls this module:

* **Not from a fast event.** Characters beyond ASCII ask Neovim
  (`vim.fn.tolower`, `vim.fn.charclass`), which a libuv callback must not do.
  Hand the batch of a finder over with `vim.schedule` before `append`.
* **Callbacks must not wait.** `text`, `boost`, the fields and `on_update` are
  called in the middle of a slice. One that lets the event loop run
  (`vim.wait`, a blocking `:sleep`, a synchronous job) would start the next
  slice inside this one. The session and the scheduler notice and do nothing
  in the nested one, so the list stays right, but the time is lost and the
  editor stalls. They may call back into the session (`append`, `set_query`,
  `set_items`, `close`): a slice whose run was overtaken that way drops what it
  was doing.

---

## How close to fzf

`TESTS/pick_core_fzf_spec.lua` compares, for a fixed list and more than 200
queries, which items match and in which order with what fzf v0.73.1 printed
(`TESTS/fixtures/pick_core_fzf.json`, written from the program by
`scripts/gen-pick-core-fzf-fixture.lua`), in three ways: `--tiebreak=index`
(the score alone), the default (then the shorter line) and `--scheme=path`.

Known differences:

* the path scheme treats `/` and `\` as separators on every system (fzf: `\`
  on Windows only), so a list of Windows paths ranks the same everywhere
* fzf's other schemes and tie-breaks (`history`, `--tiebreak=begin,end,chunk`),
  `--nth` and `--algo=v1` are not offered. As in fzf, a pair of text and term
  beyond about 100 000 cells is matched by the linear algorithm instead
* what counts as a letter, a digit or an upper-case letter beyond ASCII is
  Neovim's answer (`vim.fn.charclass`, `tolower`), not Go's `unicode` tables;
  the letters without diacritics are fzf's own table
* a byte that is no UTF-8 is a character of its own here

The matcher and the scoring are a port of `src/algo/algo.go`, the parser of
`parseTerms` in `src/pattern.go`, the tie-break of `src/result.go`, the table
of plain letters of `src/algo/normalize.go` — fzf, MIT License, Copyright (c)
2013-2026 Junegunn Choi; its license text is in [`LICENSE-fzf`](LICENSE-fzf).

---

## Measured

What counts is how long a key waits, so it is measured the way a user feels
it: an embedded Neovim with a UI attached holds a session over 100 000 paths,
keys arrive 10 ms apart (each one changes the query; every query is typed and
deleted again key by key), and the longest gap between two handled keys is
taken. Timing a list inside `vim.wait` measures something else: there the
whole chain of slices runs through without a pause.

On the development machine (Windows 11, Neovim 0.12.2, 2026-12-24, the machine
busy with other work at 100 % CPU, 7 runs of 19 queries):

| | usual gap | 95th percentile | worst gap of a run (median / max) |
| - | -: | -: | -: |
| keys that do nothing | 0 ms | 67 ms | 87 / 104 ms |
| keys that work for exactly 6 ms | 7 ms | 65 ms | 96 / 132 ms |
| the queries, each on its own | 0–15 ms | 43–69 ms | 70–106 / 94–184 ms |

So on that day the machine itself delivered keys in bursts about 60 ms apart,
and a list of 100 000 items being filtered added nothing that could be told
from it. The slices themselves keep to their budget: timed in one process, a
key that changes the query takes 6 to 8 ms and a tick 6 to 9 ms. Filtering the
whole list in one go took 0.2 to 0.8 s there (most for a query that nearly
every item matches: the path scheme traces every match back), so with a long
list the first rows are on screen at once and settle within that time.

The numbers hold for that machine and that day only. `budget_ms` is the knob:
a slice is as long as the key that arrives during it has to wait at worst.

---

## Modules

| file | what |
| ---- | ---- |
| `init.lua` | the facade: `new`, `filter`, `parse`, `matcher`, `scheduler` |
| `query.lua` | text to terms; `narrows(new, old)` |
| `matcher.lua` | a query against one text: score and tie-break key, positions |
| `algo.lua` | one term against one text (the port of fzf's algorithms) |
| `fold.lua`, `normalize_data.lua` | characters: case, class, plain letter; the schemes |
| `topk.lua` | the bounded heap |
| `scheduler.lua` | slices within a budget |
| `session.lua` | a list being filtered |
