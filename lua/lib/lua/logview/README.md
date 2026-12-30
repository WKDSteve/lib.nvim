# `lib.lua.logview`

The pure core of a log reading copy: a log file's text in, a list of parsed
entries out, and what can be done with those entries without an editor
(merge several logs by time, fold repeats, cut a time range, draw a timeline,
export Markdown, write a diff-friendly form).

No module here touches `vim`, `os` or `io`, except the JSON seam
(`lib.lua.logview.json`), which reads the global `vim` only through
`rawget(_G, "vim")`. The core runs in Neovim and in a browser Lua (Lua 5.4 in
wasmoon with a `vim` shim, as casedesk-web does).

```lua
local doc = require("lib.lua.logview.doc")

local d = doc.build(text, "Gateway-20260302.log")
d.format.id   --> "serilog_text"
d.known       --> true (false: no format claimed the file, every line is an entry)
d.entries[1]  --> { src = 1, src_end = 1, t_ms = …, time = "10:00:00.000", level = "info", kind = "INF", text = "…" }
```

## Formats and the registry

A format is a table: `id`, `label`, `detect(head, filename) -> 0..1`,
`is_start(line)`, `parse(raw, ctx) -> entry`, and optionally `finish(entries)`
(pair or merge entries), `header(lines, ctx)` (file header fields),
`has_levels`, and for a document of sections `kind = "report"` with
`sections(lines, ctx)` instead of `parse`. A format of interleaved writers adds
`stream(line) -> string|nil` (who wrote the line): a continuation line then
belongs to the last entry of its stream, so an entry's lines need not be next to
each other. Its body carries the original lines (`srcs`, in a `stack` part
`value.srcs`), `src_end` is the last of them.

lib.nvim ships the general formats (`registry.BUILTIN`): BrowserStack, Appium,
Serilog text, Serilog JSON/CLEF, FlexNet, hclog, log4net, container logs (docker, compose). A plugin adds its
own product's formats:

```lua
local registry = require("lib.lua.logview.registry")

registry.register("myplugin.logformats.agent", { before = "serilog_text" })
registry.register(require("myplugin.logformats.report")) -- at the end
registry.unregister("agent")
```

`before` puts the format in front of the one with that id; the order breaks
ties in detection (most specific first). Registering an id again replaces it.

A user's config can add or change formats as data, compiled by
`registry.resolve(specs, { where = "log_view.formats" })`; a spec needs an
`id` and `start` (a Lua pattern) or `is_start`, `time` and `level` patterns
fill the default parse, `enabled = false` hides a format. Specs that cannot be
used come back as `issues` (one sentence each) instead of an error.
`registry.list(specs)` caches the result until the specs or the register
change; `doc.build(text, path, { formats = list })` uses a given list.

## Modules

| Module | What |
| --- | --- |
| `doc` | text -> `Lib.Logview.Doc` (detect, cut, parse, `finish`, header, reports) |
| `registry` | the format register: `BUILTIN`, `register`, `unregister`, `resolve`, `list`, `detect`, `scores`, `level_of`, `raw` |
| `detect` | scoring of the head lines (`HEAD_LINES`, `THRESHOLD`) |
| `entries` | `lines(text)`, `cut(lines, is_start, stream_of)` with the original line numbers |
| `header` | the file header a format reads |
| `merge` | several docs -> one, by UTC; undated logs put on a day, logs without a zone read on the one zone the others write (`doc.zoneless`, `zone_text`) or on a given one (`build(docs, { zones = parse_zones("agent=+01:00", docs) })`) |
| `collapse` | runs of repeated entries and repeating blocks folded |
| `range` | a time range text (`24:00-25:00`, `+1h`, dates) read and applied |
| `timeline` | a timeline model and its text, Markdown and Mermaid renderings |
| `export` | the reading copy as Markdown |
| `normalize` | a masked, one-line-per-node form for diffs |
| `embed`, `stack`, `pagesource` | JSON/XML payloads, stack traces as trees, Appium page sources |
| `archive`, `encoding` | `.gz`/`.zip` unpacked in pure Lua, UTF-16/Latin-1 to UTF-8 |
| `tier` | how strongly a line carries a failure, by its words |
| `own_lines` | the original lines that belong to an entry, also where writers interleave |
| `ansi` | terminal control sequences taken out of a text or a stream of blocks (`strip`, `stream():feed`; `stream({ cr_ends_line = true })` reads a carriage return as the end of a line) |
| `json` | the JSON seam: `encode` (sorted keys, numbers as Neovim writes them), `decode` (`M.decoder`, default `vim.json.decode`), `is_null`, `null`, `is_list`, `lines` |
| `formats.*` | the general formats and `formats.shared` for writing new ones |

Types: `Lib.Logview.*` in [`@types/init.lua`](@types/init.lua).
