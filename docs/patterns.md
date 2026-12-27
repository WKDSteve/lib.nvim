# Design pattern collection

A catalogue of the classic (Gang of Four) and common modern design patterns, with a place for each in `lib.nvim`: either a pointer to the existing module that already is the pattern, or a small tested reference implementation, or — where the pattern gives little in Lua — a documented idea.

It serves three purposes:

1. **Building blocks.** The same mechanism (event bus, circuit breaker, state machine, …) is written once, tested once, and typed once.
2. **Visibility.** A `require` of a module named after the pattern tells the reader which pattern is in use.
3. **Idea pool.** Patterns are collected even when they look impractical right now. Every module says when it is not worth using in Lua.

> Status: **implemented** except where a row says *planned*. Reference modules exist for the mechanism patterns and for all GoF patterns that are not already covered by a feature module (those are `reuse` rows). Existing modules are **not** renamed — the catalogue points at them.

## Stages

| Stage | Meaning | Module |
| --- | --- | --- |
| `reuse` | lib.nvim already has the pattern as a feature module; the catalogue links to it. No second name. | existing module |
| `impl` | Small, tested reference implementation, classless where possible (closures, module tables), LuaLS types in `@types/`. **Needs a consumer:** the "Used by" cell is not a dash (`TESTS/patterns_usage_gate_spec.lua`); a pattern nobody uses is `idea`. | new `lib.lua.patterns.*` / `lib.nvim.patterns.*` |
| `idea` | The pattern is rarely useful in Lua or has no user yet. Still implemented minimally with an example; the README states **`Status: idea pool`** and why it may bring no benefit. | new, as `impl` |

43 patterns: 9 `reuse`, 3 `impl`, 31 `idea`.

## Naming and placement

- Editor-independent patterns: `lib.lua.patterns.<name>`. Anything that needs `vim` (timers, autocmds, buffers): `lib.nvim.patterns.<name>`.
- `<name>` is the pattern name in snake_case (`chain_of_responsibility`, `template_method`).
- One module per directory with `init.lua`, a README from the [template](patterns-template.md), tests in `TESTS/`, types in `@types/` (see [conventions](conventions.md)).
- Lua note: many patterns need no class. Observer is an event table or an autocmd, Strategy is a function table, Facade is the module API, Singleton is the module table itself. The READMEs show the classless form first.

## Catalogue

The last column, **Used by**, is generated: which sibling repos require the module (from their docmap module maps), `lib.nvim only` when only lib.nvim itself does, a dash when nobody does. It is a snapshot of the maps on the machine that ran `nvim --headless -u NONE -l scripts/pattern_usage.lua` (`--check` verifies it); a dash means "no map among those read", not dead code. See [`lib.nvim.dev.pattern_usage`](../lua/lib/nvim/dev/README.md).

### Creational (GoF)

| Pattern | Stage | Module | In Lua | Seen in the author's plugins | Used by |
| --- | --- | --- | --- | --- | --- |
| [abstract_factory](https://refactoring.guru/design-patterns/abstract-factory) | `idea` | [`lib.lua.patterns.abstract_factory`](../lua/lib/lua/patterns/abstract_factory/README.md) | A table of constructors that always come as a matching set (e.g. one theme = icons + highlights + borders). | `reposcope.nvim/lua/reposcope/controllers/provider_controller.lua:27` | — |
| [builder](https://refactoring.guru/design-patterns/builder) | `idea` | [`lib.lua.patterns.builder`](../lua/lib/lua/patterns/builder/README.md) — see also `lib.nvim.bindings.usercmd.composer` (fluent builder) | Chained setters that collect options and a final `build()` that validates once. | `testing.nvim/lua/testing/core/result.lua:98`, `filetree.nvim/lua/filetree/features/system/file_clipboard/backend.lua:119` | — |
| [factory_method](https://refactoring.guru/design-patterns/factory-method) | `idea` | [`lib.lua.patterns.factory_method`](../lua/lib/lua/patterns/factory_method/README.md) | A `new(kind, ...)` that picks the constructor from a table instead of an if/elseif chain. | `runtime-analysis.nvim/lua/runtime-analysis/telemetry/init.lua:376`, `testing.nvim/lua/testing/guard/init.lua:107` | — |
| [prototype](https://refactoring.guru/design-patterns/prototype) | `idea` | [`lib.lua.patterns.prototype`](../lua/lib/lua/patterns/prototype/README.md) — see also `lib.lua.class` (extend) | Create objects by cloning a template (`vim.deepcopy`, `setmetatable({}, {__index = proto})`). | `streamtap/extension/src/hook.js:471` | — |
| [singleton](https://refactoring.guru/design-patterns/singleton) | `idea` | [`lib.lua.patterns.singleton`](../lua/lib/lua/patterns/singleton/README.md) | In Lua a module table already is the singleton (`local M = {}`); this module only adds a lazy holder (`new(factory):get()`). | `runtime-analysis.nvim/lua/runtime-analysis/telemetry/init.lua:376`, `testing.nvim/lua/testing/statelock.lua:86` | — |

### Structural (GoF)

| Pattern | Stage | Module | In Lua | Seen in the author's plugins | Used by |
| --- | --- | --- | --- | --- | --- |
| [adapter](https://refactoring.guru/design-patterns/adapter) | `idea` | [`lib.lua.patterns.adapter`](../lua/lib/lua/patterns/adapter/README.md) | Wrap a foreign API into the interface the caller expects (explorer providers, picker backends). Explorer detection/path/reload: `lib.nvim.explorer`. | `runtime-analysis.nvim/lua/runtime-analysis/telemetry/lazy.lua:1`, `testing.nvim/lua/testing/dialect/busted.lua:439` | — |
| [bridge](https://refactoring.guru/design-patterns/bridge) | `idea` | [`lib.lua.patterns.bridge`](../lua/lib/lua/patterns/bridge/README.md) | Split an abstraction from its implementation so both vary independently. | `appkit/crates/appkit-hub/src/hub.rs:7`, `takt/crates/takt-backend/src/lib.rs:85` | — |
| [composite](https://refactoring.guru/design-patterns/composite) | `impl` | [`lib.lua.patterns.composite`](../lua/lib/lua/patterns/composite/README.md) — see also `lib.nvim.progress` (fan-out handle) | Treat a group like one element: the same call on a node and on a list of nodes. | `testing.nvim/lua/testing/bindings/usrcmds.lua:611`, `docmap-desktop/src-tauri/src/menu.rs:110` | lib.nvim only |
| [decorator](https://refactoring.guru/design-patterns/decorator) | `idea` | [`lib.lua.patterns.decorator`](../lua/lib/lua/patterns/decorator/README.md) — see also `lib.strategies.telemetry_wrap` | Wrap a function or object to add behaviour (timing, logging, guards) without changing its API. | `runtime-analysis.nvim/lua/runtime-analysis/telemetry/registry.lua:111`, `testing.nvim/lua/testing/guard/patch.lua:33` | — |
| [facade](https://refactoring.guru/design-patterns/facade) | `idea` | [`lib.lua.patterns.facade`](../lua/lib/lua/patterns/facade/README.md) — see also `lib.strategies.eager` (the lib aggregator) | One small module API in front of several submodules; the helper re-exports lazily. | `runtime-analysis.nvim/lua/runtime-analysis/init.lua:132`, `testing.nvim/lua/testing/cli.lua:838` | — |
| [flyweight](https://refactoring.guru/design-patterns/flyweight) | `idea` | [`lib.lua.patterns.flyweight`](../lua/lib/lua/patterns/flyweight/README.md) | Share identical immutable state between many objects (interned strings/tables, shared wrappers). | `runtime-analysis.nvim/lua/runtime-analysis/telemetry/registry.lua:285`, `rules.nvim/lua/rules/util/sandbox.lua:40` | — |
| [proxy](https://refactoring.guru/design-patterns/proxy) | `reuse` | `lib.lua.lazy` | A stand-in with the same interface that controls access (lazy load, caching, counting). | `runtime-analysis.nvim/lua/runtime-analysis/telemetry/registry.lua:111`, `testing.nvim/lua/testing/guard/patch.lua:33` | debugging, my, ui |

### Behavioral (GoF)

| Pattern | Stage | Module | In Lua | Seen in the author's plugins | Used by |
| --- | --- | --- | --- | --- | --- |
| [chain_of_responsibility](https://refactoring.guru/design-patterns/chain-of-responsibility) | `idea` | [`lib.lua.patterns.chain_of_responsibility`](../lua/lib/lua/patterns/chain_of_responsibility/README.md) — see also `lib.nvim.bindings.autocmd.dispatcher` | An ordered list of handlers; the first one that claims the request ends the chain. | `testing.nvim/lua/testing/deps.lua:156`, `casedesk.nvim/lua/casedesk/ai/init.lua:626` | — |
| [command](https://refactoring.guru/design-patterns/command) | `idea` | [`lib.lua.patterns.command`](../lua/lib/lua/patterns/command/README.md) — see also `lib.nvim.bindings.usercmd.composer` | An action as data (`do`/`undo`, name, args) so it can be queued, logged or undone. | `runtime-analysis.nvim/lua/runtime-analysis/bindings/usrcmds.lua:1011`, `testing.nvim/lua/testing/bindings/usrcmds.lua:611` | — |
| [interpreter](https://refactoring.guru/design-patterns/interpreter) | `idea` | [`lib.lua.patterns.interpreter`](../lua/lib/lua/patterns/interpreter/README.md) — see also `lib.lua.range` (tiny grammar) | Evaluate a small grammar by walking its parsed tree; mostly a parser plus an evaluator table. | `testing.nvim/lua/testing/args.lua:590` | — |
| [iterator](https://refactoring.guru/design-patterns/iterator) | `idea` | [`lib.lua.patterns.iterator`](../lua/lib/lua/patterns/iterator/README.md) | Walk a structure without exposing it: stateful `next()` objects and stateless `for` iterators. | `rules.nvim/lua/rules/engine/gate.lua:26`, `cmdlog.nvim/lua/cmdlog/ui/cycle.lua:9` | — |
| [mediator](https://refactoring.guru/design-patterns/mediator) | `idea` | [`lib.lua.patterns.mediator`](../lua/lib/lua/patterns/mediator/README.md) — see also `lib.nvim.bindings.autocmd.dispatcher` | Components talk to one coordinator instead of to each other. | `docmap.nvim/lua/docmap/bindings/autocmds.lua:45`, `filetree.nvim/lua/filetree/commands.lua:1` | — |
| [memento](https://refactoring.guru/design-patterns/memento) | `reuse` | `lib.nvim.checkpoint`, `lib.nvim.ui.kit.history` | Snapshot state so it can be restored (undo stack, file checkpoints, back/forward). | `testing.nvim/lua/testing/isolation/snapshot.lua:1`, `tasks.nvim/lua/tasks_nvim/mutate.lua:2334` | tasks, ui |
| [observer](https://refactoring.guru/design-patterns/observer) | `reuse` | `lib.nvim.hooks` | Subscribers are notified on change; `on()` returns the unsubscribe function. | `runtime-analysis.nvim/lua/runtime-analysis/startup/init.lua:200`, `testing.nvim/lua/testing/state.lua:673` | replacer |
| [state](https://refactoring.guru/design-patterns/state) | `idea` | [`lib.lua.patterns.state`](../lua/lib/lua/patterns/state/README.md) | Behaviour switches with the current state object (a table of handlers per state). | `docmap-desktop/src-tauri/src/main.rs:1283`, `hover.nvim/lua/hover/preview/playback.lua:82` | — |
| [strategy](https://refactoring.guru/design-patterns/strategy) | `idea` | [`lib.lua.patterns.strategy`](../lua/lib/lua/patterns/strategy/README.md) — see also `lib.strategies` | Interchangeable algorithms behind one call; in Lua usually a function table with a fallback. | `runtime-analysis.nvim/lua/runtime-analysis/curl.lua:107`, `testing.nvim/lua/testing/report/init.lua:16` | — |
| [template_method](https://refactoring.guru/design-patterns/template-method) | `idea` | [`lib.lua.patterns.template_method`](../lua/lib/lua/patterns/template_method/README.md) — see also `lib.lua.class` | A fixed skeleton whose steps are overridable hooks. | `runtime-analysis.nvim/lua/runtime-analysis/runner.lua:84`, `testing.nvim/lua/testing/dialect/harness_conventions.lua:182` | — |
| [visitor](https://refactoring.guru/design-patterns/visitor) | `idea` | [`lib.lua.patterns.visitor`](../lua/lib/lua/patterns/visitor/README.md) | Add operations to a node structure from outside via a table of per-kind handlers. | - | — |

### Modern

| Pattern | Stage | Module | In Lua | Seen in the author's plugins | Used by |
| --- | --- | --- | --- | --- | --- |
| registry | `reuse` | `lib.nvim.registry` | Keyed entries that register themselves; lookups answer in registration order. | `runtime-analysis.nvim/lua/runtime-analysis/telemetry/registry.lua:285`, `testing.nvim/lua/testing/dialect/init.lua:89` | docmap |
| dependency_injection | `idea` | [`lib.lua.patterns.dependency_injection`](../lua/lib/lua/patterns/dependency_injection/README.md) | Pass collaborators in (constructor/`opts`) instead of requiring them inside; makes fakes trivial in tests. | `runtime-analysis.nvim/lua/runtime-analysis/env.lua:183`, `testing.nvim/lua/testing/run/pool.lua:115` | — |
| event_bus | `idea` | [`lib.lua.patterns.event_bus`](../lua/lib/lua/patterns/event_bus/README.md) — see also `lib.nvim.hooks` | Pure-Lua publish/subscribe on named topics, without the editor. | `casedesk.nvim/lua/casedesk/tabgroup.lua:536`, `filetree.nvim/lua/filetree/features/infra/hooks_api/init.lua:71` | — |
| middleware | `idea` | [`lib.lua.patterns.middleware`](../lua/lib/lua/patterns/middleware/README.md) | A stage list where each stage gets `(ctx, next)`; request/response pipelines. | `testing.nvim/lua/testing/conformance/catalog.lua:14`, `casedesk.nvim/lua/casedesk/ai/init.lua:626` | — |
| repository | `idea` | [`lib.lua.patterns.repository`](../lua/lib/lua/patterns/repository/README.md) — see also `lib.nvim.store` | Hide storage behind a collection-like API (`get`/`put`/`find`/`delete`). | `docmap-desktop/src-tauri/src/main.rs:594`, `cmdlog.nvim/lua/cmdlog/core/store.lua:46` | — |
| lazy_init | `reuse` | `lib.lua.lazy` | Create or load on first access, not at startup. | `runtime-analysis.nvim/lua/runtime-analysis/startup/init.lua:155`, `testing.nvim/lua/testing/dialect/init.lua:89` | debugging, my, ui |
| null_object | `reuse` | `lib.lua.null` | A do-nothing stand-in instead of `nil` checks. | `runtime-analysis.nvim/lua/runtime-analysis/runner.lua:116`, `testing.nvim/lua/testing/guard/init.lua:38` | casedesk, data, my |
| object_pool | `idea` | [`lib.lua.patterns.object_pool`](../lua/lib/lua/patterns/object_pool/README.md) | Reuse expensive objects (scratch buffers, timers) via acquire/release. | `testing.nvim/lua/testing/run/pool.lua:163`, `gitsuite.nvim/lua/gitsuite/features/dashboard/view.lua:1244` | — |
| promise | `reuse` | `lib.nvim.async` | Futures/coroutine await for non-blocking flows. | `docmap-desktop/src/lib/status-cache.js:14`, `hover.nvim/lua/hover/init.lua:595` | github_stats, gitsuite, images, testing |
| debounce | `reuse` | `lib.nvim.debounce` | Collapse bursts of calls into one trailing call. | `runtime-analysis.nvim/lua/runtime-analysis/telemetry/init.lua:840`, `testing.nvim/lua/testing/run/watch.lua:162` | 19 repos (ai, cascade, casedesk, …) |
| throttle | `impl` | [`lib.nvim.patterns.throttle`](../lua/lib/nvim/patterns/throttle/README.md) — see also `lib.nvim.debounce` | At most one call per interval (leading and/or trailing). | `runtime-analysis.nvim/lua/runtime-analysis/telemetry/init.lua:840`, `testing.nvim/lua/testing/run/watch.lua:162` | mdview, replacer |
| circuit_breaker | `idea` | [`lib.lua.patterns.circuit_breaker`](../lua/lib/lua/patterns/circuit_breaker/README.md) | After N failures stop calling for a while (closed/open/half-open). | `rules.nvim/lua/rules/engine/checks/init.lua:51`, `ai.nvim/lua/ai/keys.lua:457` | — |
| retry_backoff | `impl` | [`lib.nvim.patterns.retry_backoff`](../lua/lib/nvim/patterns/retry_backoff/README.md) — see also `lib.nvim.cross.fs.mutate` (retry) | Retry with growing delay and a budget. | `my.nvim/lua/my/config/persist.lua:276`, `streamtap/extension/src/sink-link.js:341` | lib.nvim only |
| cache_aside | `reuse` | `lib.lua.memo`, `lib.nvim.cache` | Look in the cache first, compute and store on a miss. | `runtime-analysis.nvim/lua/runtime-analysis/statusline.lua:54`, `testing.nvim/lua/testing/cache/hash.lua:152` | docmap, lsp, my |
| specification | `idea` | [`lib.lua.patterns.specification`](../lua/lib/lua/patterns/specification/README.md) | Rules as composable predicates (`and_`, `or_`, `not_`). | `docmap-desktop/src-tauri/src/server.rs:99`, `hover.nvim/lua/hover/switches.lua:48` | — |
| result | `idea` | [`lib.lua.patterns.result`](../lua/lib/lua/patterns/result/README.md) — see also `lib.lua.error` | Errors as values: `ok, err` pairs with helpers (`map`, `unwrap_or`). | `runtime-analysis.nvim/lua/runtime-analysis/runner.lua:116`, `testing.nvim/lua/testing/args.lua:590` | — |
| reducer | `idea` | [`lib.lua.patterns.reducer`](../lua/lib/lua/patterns/reducer/README.md) | State = reduce(state, action); the Elm/MVU architecture for UI state. | `gitsuite.nvim/lua/gitsuite/features/plugins/report_ui/model.lua:38` | — |
| state_machine | `idea` | [`lib.lua.patterns.state_machine`](../lua/lib/lua/patterns/state_machine/README.md) | Declared states and transitions with guards; a table-driven cousin of State. | `docmap-desktop/src-tauri/src/main.rs:1283`, `hover.nvim/lua/hover/preview/playback.lua:82` | — |
| unit_of_work | `idea` | [`lib.lua.patterns.unit_of_work`](../lua/lib/lua/patterns/unit_of_work/README.md) — see also `lib.lua.context_manager` | Collect changes and commit or roll back as one (bracket around a batch). | `tasks.nvim/lua/tasks_nvim/fsio.lua:68`, `docmap-desktop/src-tauri/src/main.rs:594` | — |
| saga | `idea` | [`lib.lua.patterns.saga`](../lua/lib/lua/patterns/saga/README.md) | A multi-step process with a compensating step per action. | `tasks.nvim/lua/tasks_nvim/mutate.lua:2334` | — |

## Detection signals

How to recognise a pattern in code that does not `require` its module: a hand-built registry, a timer that is a
debounce, a table of states. This is the catalogue a pattern detector reads; it is kept here, next to the modules, and
nowhere else. Seven patterns are described so far; the others follow when a detector for them exists.
The detector is [`lib.nvim.patterns.detect`](../lua/lib/nvim/patterns/detect/README.md); its README says how each row
becomes a check and how often it was wrong on real code.

Three levels of certainty, from the research behind it (prototype over `lib.nvim`, `gitsuite.nvim` and `filetree.nvim`):

- **Certain:** a `require` of the module in the *Module* column. Nothing else is needed.
- **Structure:** a Tree-sitter query over the Lua tree (the parser ships with Neovim). This is the real signal; it is
  what separates the false alarms listed in the last column.
- **Pre-filter:** a text pattern that only selects files for the structure check. On its own it is too coarse: of nine
  `M.register*` hits in gitsuite and filetree, five were registries and four were setup functions that happen to be
  called `register`; of three `new_timer` hits, one was a timeout, not a debounce; the one memoize hit was a dispatch
  table.

Patterns that cannot be told apart from ordinary Lua (facade, singleton, adapter: nearly every module is one) have no
row and get none.

| Detector | Module | Structure (the signal) | Pre-filter | Known variants | Not this pattern |
| --- | --- | --- | --- | --- | --- |
| registry | `lib.nvim.registry` | A function named `register*` whose body writes into a table that lives at module level (`T[key] = v`, `table.insert(T, …)`); a second function of the same module reads that table (`get`, `find`, a loop in registration order). | `register%w*%s*[=(]`, `_registry`, `providers` | Map `name -> value` (filetree `adapter/init.lua`, ai.nvim providers); ordered list of `{id, fn}` where `register` replaces by id and the first answer wins (filetree `roots.lua`, `create_names.lua`); `register`/`unregister`/`list` triple (ui.nvim tabline styles, statusline variants); integer ids handed out by `register` (ui.nvim clickable); composer argument types (`composer.register_type`), which already sit on `lib.nvim.registry`. | A `register` that only calls other APIs (keymaps, autocmds, user commands) and stores nothing (gitsuite `bindings/*`); a closed constant table with no `register` (testing.nvim `REPORTERS`: strategy table, see strategy); a weak-keyed bookkeeping table (`__mode = "k"`) with no lookup by key. |
| debounce | `lib.nvim.debounce` (trailing); `lib.nvim.patterns.throttle` (leading, at most once per interval) | A timer started with a delay and no repeat (`timer:start(ms, 0, …)` or `vim.defer_fn`) inside a function that first stops or replaces the previous timer (`timer:stop()`, `close`, a generation counter); the callback runs the work once. Throttle: a timestamp compared with an interval (`now - last < ms`) that drops or defers the call. | `new_timer`, `defer_fn`, `debounce`, `throttle`, `_ms` | One timer per buffer or key in a table (markdown `refs.lua`, lsp.nvim handlers, language.nvim spell); leading edge plus one trailing timer (mdview `live_push.lua`); quiet period with a `max_wait` cap (testing.nvim `run/watch.lua`, appkit `store.rs` `settle()`); a counter of skipped calls (`new_with_counter`); a polled state object instead of a timer (testing.nvim watch). | A timer with a repeat interval (`start(ms, ms)`): periodic flush or poll (runtime-analysis telemetry flush); a one-shot timeout that cancels or fails a request instead of coalescing calls; a cooldown after failures (that is circuit_breaker). |
| event_bus | `lib.lua.patterns.event_bus` (pure Lua); `lib.nvim.hooks` (editor, priorities, veto) | A table of listener lists keyed by topic, an `on`/`subscribe` that appends a function to it (and usually returns or offers a way to remove it), and an `emit`/`fire`/`run` that loops over the list for one topic and calls each listener. | `listeners`, `subscribers`, `:on(`, `emit`, `once`, `off` | `on`/`once`/`off`/`emit` with handler ids and an event-to-ids index (filetree `hooks_api`); fan-out of one call to all subscribed instances (runtime-analysis telemetry `dispatch()`); `User` autocmds with a payload as the bus (gitsuite `events.lua`, sessions, terminal: a fire-side module, the listeners live elsewhere); one merged payload flushed per tick (spotlight `events.lua`). | A single callback field (`opts.on_done`): a hook, not a bus; an augroup that only wires several handlers to built-in events (mdview `bindings/autocmds`); an emitter with no `emit` call anywhere in the repo is a bus without traffic (filetree `hooks_api`, by its own header): report it, with that note. |
| retry_backoff | `lib.nvim.patterns.retry_backoff` | An attempt counter compared with a maximum, and a delay that grows with it (`delay * 2`, `base * factor ^ n`, capped by `math.min`) before the next try is scheduled (`defer_fn`, timer); often a reset of the delay after success. | `retry`, `attempt`, `backoff`, `max_attempts`, `* 2` | Bounded retries of a coalesced write (my.nvim `config/persist.lua`); doubling reconnect delay that resets only after the link stayed up (streamtap `sink-link.js`); supervisor that restarts with `backoff()` and `max_attempts` (lsp.nvim `supervisor.lua`); a synchronous retry around one file operation whose delay doubles each round (`lib.nvim.cross.fs.mutate`, `retry` and `backoff_ms`). | A fixed list of fallbacks tried in order (chain_of_responsibility); a cooldown that blocks all calls after N failures (circuit_breaker); one immediate second try with no delay. |
| state_machine | `lib.lua.patterns.state_machine` (declared transitions); `lib.lua.patterns.state` (handler table per state) | A variable that holds one of a closed set of string states, assigned in several places, and either a table keyed by state (`handlers[state]`, `{ from, event, to }` rows) or comparisons of that variable that guard each transition (`if s.phase == "fetching" then … s.phase = "done"`). | `state =`, `phase =`, `status =`, `transitions`, `"idle"`, `"running"` | Phases with a generation counter that invalidates callbacks of a superseded run (gitsuite `repo_state.lua`, hover `playback.lua`); a line scanner whose state is several booleans (markdown `render.lua` `scan_fences`); sum types or unions outside Lua (Rust enums `Idle/Running/Done/Failed`, TypeScript `'live' \| 'reconnecting' \| 'offline'`). | A `status` field that is only written once and read for display (a result, not a machine); a configuration enum read in one `if` chain (strategy); a boolean flag pair without transitions. |
| memoize | `lib.lua.memo` (`memo.fn`, LRU); `lib.nvim.cache` (memory with TTL, disk, invocation) | A table at module or closure level indexed by a key computed from the arguments; the function returns the stored value when present, otherwise computes, stores and returns it. With TTL or invalidation: an `expires_at` or a version (`changedtick`) stored next to the value. | `cache`, `_cache`, `memo`, `ttl`, `expires`, `changedtick` | Whole-result cache with a short TTL and an explicit `invalidate()` (runtime-analysis `statusline.lua`); content-hash index loaded lazily (testing.nvim `cache/hash.lua`); per-buffer cache keyed by `changedtick` (my.nvim breadcrumbs); LRU with eviction (`lib.lua.memo.lru`). | A table of functions keyed by a name (a dispatch or strategy table: the one memoize hit of the prototype); a lazy module handle loaded once (lazy_init, `lib.lua.lazy`); a store that is written by one side and read by another without a compute-on-miss (repository). |
| strategy | `lib.lua.patterns.strategy` | A table bound to a name whose values are all functions (two or more, written in place or named ones of the file), one of them picked by a key known only at run time and then called (or handed to the caller). | `function` | Dispatch by subcommand, format or event kind (`COMMANDS[name]`); comparators by sort key (`LESS[m.sort] or LESS.name`); loaders by name; a field of the module (`M.routes[name]`). | A table that also grows by a key (registry); one indexed by a state (state_machine); a loop over every entry; a key written in the code; a record that holds data besides functions; a list of functions tried in order (chain_of_responsibility). |

## By stage

- **reuse** (9): proxy, memento, observer, registry, lazy_init, null_object, promise, debounce, cache_aside
- **impl** (3): composite, throttle, retry_backoff
- **idea** (31): abstract_factory, builder, factory_method, prototype, singleton, adapter, bridge, decorator, facade, flyweight, chain_of_responsibility, command, interpreter, iterator, mediator, state, strategy, template_method, visitor, dependency_injection, event_bus, middleware, repository, object_pool, circuit_breaker, specification, result, reducer, state_machine, unit_of_work, saga

## Not in the catalogue

- **Module / Singleton as a module:** every `local M = {}` file is one; there is nothing to import.
- **Service Locator:** treated as an anti-pattern here; use dependency injection or the registry.
- **Active Record, MVC, MVVM:** architecture styles, not building blocks.

## Related

- [conventions](conventions.md), [modules](modules.md)
- Template for a pattern README: [patterns-template.md](patterns-template.md)
