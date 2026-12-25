# `lib.nvim.patterns.detect`

> Not a pattern: a tool *about* the patterns. It reads Lua code and reports where a pattern is built, by hand or from `lib.nvim`. It changes nothing.

Which module of a repo holds which pattern, with a confidence, and whether it is a `lib.nvim` module or an own build (`uses_lib`). The consumers show it: `insights.nvim` as a table, `docmap.nvim` as a layer on the module map. Both only display; the detection lives here once.

## Usage

```lua
local detect = require("lib.nvim.patterns.detect")

local findings, stats = detect.scan("path/to/repo")   -- every *.lua below it
for _, f in ipairs(findings) do
  print(f.path, f.line, f.pattern, f.confidence, f.uses_lib, f.reason)
end

detect.scan_file("lua/x.lua")                            -- one file on disk
detect.scan_source(text, { path = "x.lua" })             -- source text, e.g. an unsaved buffer
detect.scan(root, { patterns = { "registry" }, min_confidence = 0.8, exclude = { "vendor" } })
```

### In steps, inside the editor

`scan` answers in one call, and that call takes seconds on a large tree (lib.nvim, 810 Lua files: about 3 s). A view in the editor uses `scan_steps`: it returns at once, works in slices of about 5 ms, and ends with what `scan` would have returned, in the same order.

```lua
local handle, reason = detect.scan_steps(root, {
  on_progress = function(done, total, path) end, -- after each Lua file
}, function(findings, stats)                     -- once; `nil, reason` when the scan fails
end)
handle:cancel()                                  -- `on_done` is then never called
```

- A second start discards the scan still running: its `on_done` is never called (`handle.cancelled`). Consumers that must not discard each other give their scans a `key`.
- `nil, reason` at once, and nothing started or discarded, when the root is no directory or no Lua parser exists.
- The other options of `scan` work the same; `budget_ms` sets the length of a slice (default 5), `defer` how the next one is scheduled (default `vim.schedule`).
- A file over 32 KB is parsed through an unlisted scratch buffer, which is removed after the file: Neovim slices the parse of a buffer, not that of a string. A parse that takes longer than `'redrawtime'` in all counts the file as skipped. A scratch buffer that someone else wipes or unloads ends the scan with `on_done(nil, reason)`.

Measured on `lib.nvim/lua` (810 files, 2026-12-25, Windows workstation, other work on the machine): 844 slices, 99 % of them at most 7.5 ms, one over 10 ms (20 ms); 4.5 s instead of 3 s in all. The scheduled parse steps of a 750 KB file stayed at 3.3 ms.

`on_progress` reaches `done == total` with the last file; the pass *Across files* runs after that, in slices too, and then `on_done` follows.

### A finding

| Field | Meaning |
| --- | --- |
| `pattern` | `registry`, `debounce`, `event_bus`, `retry_backoff`, `state_machine`, `memoize`, `strategy` (`detect.patterns()` lists them with their `lib.nvim` modules) |
| `path`, `line` | relative to the scanned root (`/` separators), 1-based |
| `confidence` | 0..1, see below |
| `reader` | a registry read in another file: `{ path, line }` of the read (`scan` and `scan_steps` only) |
| `uses_lib` | `true`: the file requires the `lib.nvim` module of the pattern (`module` names it); `false`: built by hand |
| `variant` | debounce: `trailing`, `generation`, `throttle`; memoize: `ttl`; state_machine: `transitions` |
| `symbol`, `reason` | the function or variable the finding keys on (for a function without a name, the nearest named one around it); one sentence why |

`scan` returns `nil, reason` when the root is no directory or no Lua parser exists. `stats` counts `files`, `parsed` and `skipped` (too large, unreadable). `TESTS`, `tests`, `.deps`, `.git`, `.claude`, `node_modules` and `target` are not scanned: a test builds patterns on purpose.

## How it decides

Three levels, the catalogue is the "Detection signals" table of [docs/patterns.md](../../../../../docs/patterns.md):

1. **Certain** (confidence 1): a `require` of the `lib.nvim` module (`require(...)` or `pcall(require, ...)`, the module or one of its submodules). A file that requires it is taken as using it, so no structural finding of the same pattern is reported for it: a wrapper around `lib.nvim.registry` is not a second registry.
2. **Structure** (0.5 to 0.95): a walk over the Tree-sitter tree of the file; this is the real signal.
3. **Pre-filter**: a text pattern that only chooses which detectors run on a file. It never makes a finding.

Confidence reading: **0.85 and up** the shape is there in full; **0.6 to 0.85** the shape is there, one part of it is missing (a registry nobody reads in this file, an emitter without `emit`, a state variable without a guarded transition); **below 0.6** a table that looks like it (bare `{ from, to }` rows).

| Pattern | Structure it needs | What it is told apart from |
| --- | --- | --- |
| registry | a `register*` function stores into a table that outlives the call (dynamic key, or `table.insert`), another function reads that table | a `register` that only calls APIs; a parameter that shadows the table; literal keys (config); a weak-keyed table |
| debounce | `timer:start(ms, 0, …)` where the previous timer of a kept variable is stopped or closed; `defer_fn` plus a generation counter compared with `==`/`~=`; `now - last < ms` as an `if` condition (once per function) | a one-shot timeout made and closed in one function; a periodic `start(ms, ms)`; a retry counter compared with `<`/`>=`; a timestamp compare used as a value |
| event_bus | `on`/`subscribe` appends to a list kept per topic, an `emit`/`fire` function reads that table | one callback field (`opts.on_done`); autocmd wiring |
| retry_backoff | a delay that grows in place (`delay = delay * 2`, `base * 2 ^ attempt`) plus an attempt bound or a scheduled next try | a fixed fallback list; one immediate second try; `timeout * 1000` (a unit, not growth) |
| state_machine | a state-named variable with several string values, transitions guarded by its current value and/or a table indexed by it; rows `{ from, event, to }` | a status written once; booleans; an enum that is only read |
| memoize | a function reads `C[key]`, short-circuits on a hit, stores on a miss and hands the value back | a dispatch table; a lazy handle without a key; a subscription; a seen-set (`warned[k] = true`) |
| strategy | a named table of two or more functions, one picked by a key that is not written in the code, then called; 0.85 where an unknown key is handled (`or`, `if T[k]`, `if not f`), 0.75 without, 0.6 where it is only handed on | a registry (the table grows); a state (`handlers[state]`); a loop over all entries; a record with data fields; a list |

A finding is reported once, at the innermost function that holds it: the functions around it do not repeat it, and have a finding of their own only for what lies outside it.

### Across files

A registry nobody reads in its own file (0.6) is looked up in the rest of the tree by `scan` and `scan_steps` (`scan_file` and `scan_source` see one file and stay at 0.6). With a reader elsewhere it goes up to 0.9, and `reader` and `reason` name the place. `min_confidence` is applied after that.

- The written table is known as a field path on a module: `return M`, `M.providers = providers`, `return { providers = providers }`, or a table of another module reached through `require` (`local state = require("state")`, `state.hooks[#state.hooks + 1] = fn`).
- A reader is another file that gets there through `require` (also `pcall(require, …)`, and locals bound to it, `local list = require("x").list`) and takes an element or a field, loops over the table or hands it on. Writes (`t[k] = v`, `t = {}`, `table.insert(t, v)`) and reads inside `register*`/`unregister*` do not count.
- Where the module itself is the table (`M[name] = fn`), only an element read with a key of its own (`m[name]`) or a loop counts: `m.name` there is as often a function call.
- Not followed: a module re-exported by another one, a `require` behind an accessor function, a local that is not exported. Locals of a reader are followed by name, not by scope: two locals of one name in one file count as one.

On 2026-12-25 over ten repos this connected one finding (`insights.nvim`, `register_ui` appends to `M.UIS`, read in `bindings/usrcmds.lua`; checked, right) and left seven at 0.6, all bookkeeping (`removers`, `warned`, `wk_applied`, `self.offs`).

Not detectable and not attempted: facade, singleton, adapter (nearly every module is one).

## Measured on real code

Run on 2026-12-20 (`scan(<repo>/lua)`, STEVESPC), the findings with `uses_lib = false` read one by one against the code they point at:

| Repo | Lua files | Hand-built findings | Right | Doubtful | Wrong |
| --- | --- | --- | --- | --- | --- |
| `filetree.nvim` | 201 | 16 | 12 | 2 | 2 |
| `gitsuite.nvim` | 100 | 14 | 9 | 3 | 2 |
| `lib.nvim` | 763 | 51 | see below | see below | see below |

- `lib.nvim` itself: all 6 findings below 0.85 were read and are wrong (flags and bookkeeping that a `register` writes: `warned`, `wk_applied`, `self.offs`; the 256-row edge list of `crossfeature/data.lua`; a `status` attribute). Of the 45 at 0.85 or more only 6 were read (4 right; doubtful: the 1 s grace timer of `net/server` and the node-kind `state` of `tree`); the rest were not read one by one, so the table gives no rate for that tier.
- *Doubtful* is a get-or-create that is memoize in effect but not a cache of a computed value (`nodes[path]` of a folder tree, a pane per name, a lock per path, an adapter loaded by name).
- *Wrong* in filetree: `watchers[dir]` (a handle with a reference count) and `removers` in `native/source` (bookkeeping around a registry). In gitsuite: `groups[key]` (a grouping loop) and the `running` counter of `bulk.pump` (a concurrency count, not a generation).
- The prototype of the research (text patterns only) was wrong on 4 of 9 `register*` hits in gitsuite and filetree. Here the four setup functions (`gitsuite/bindings/*`) are not reported; the five real registries are (`TESTS/patterns_detect_spec.lua` builds the nine).
- A real positive: `filetree.nvim/lua/filetree/roots.lua` as of `6caa8fe` and `9ac48c2` (before the move to `lib.nvim.registry`, `25582b0`) is found as a registry at 0.9 with `uses_lib = false`, from `25582b0` on as `uses_lib = true`.

- strategy, on 2026-12-25 over the same ten repos as in *Across files*: 21 findings, each read at the place of the pick; all pick a function from a table. One is a stretch: `SUBMODULES` of tasks.nvim is a lazy loader in an `__index`. What was missed was not measured.

Limits that remain: a `{ from, to }` list of edges looks like transition rows (reported at 0.5); a get-or-create looks like a memoize; strategy finds a table by its name, not by its scope, so two locals of one name in one file count as one. The confidence says so; consumers show it instead of hiding it.

## Tests

`TESTS/patterns_detect_spec.lua`: a positive and a negative per detector (the negatives are the false alarms of the research), the nine `register*` cases, the `require` forms, `scan` on a temporary tree (skipped directories, sorting, size limit, an unreadable root). Every rule was sabotaged once to see its test go red.

`TESTS/patterns_detect_steps_spec.lua`: `scan_steps` against `scan` on the same tree, progress, cancel (before the first slice, from `on_progress`, while a large file is parsed), a second start, a failing detector, and the processor time of the longest slice over a 750 KB file.

`TESTS/patterns_detect_link_spec.lua`: the second pass, one positive per way from the writer to the reader, the negatives (writes, calls, another module, a shadowing parameter, a test file as reader), `min_confidence` and `scan_steps`.
