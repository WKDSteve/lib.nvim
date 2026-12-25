# `lib.nvim.logview`

The reading copy of a log as a view: a scratch buffer with one row per entry, never written, the original file
untouched. Bodies (a stack trace, a JSON payload, a page source) unfold on demand; the rows come from a
[`lib.nvim.tree`](../tree/README.md) over the entries, and unfolding replaces just the touched lines.

The parsing is not here: [`lib.lua.logview`](../../lua/logview/README.md) turns a log's text into a doc of
entries, without an editor. This module shows such a doc.

```lua
local view = require("lib.nvim.logview").create({ name = "myplugin" })

local doc = require("lib.lua.logview.doc").build(text, path)
local buf, win = view.open(doc)                       -- a split beside the current window
view.open(doc, { tz = "utc", filter = "timeout" })    -- start on UTC, filtered
```

Nothing loads the view but its caller: `require("lib")` and `require("lib.nvim")` stay as light as before.

## What a reader gets

| Key | Action |
| --- | ------ |
| `<CR>` `za` `zo` `zc` `zM` `zR` | unfold and fold an entry or a node of its body |
| `gO` | the original file at this line, in the window beside |
| `gP` | a stack frame to its source where the host knows one, else like `gO` |
| `]e` `[e` `]w` `[w` | next and previous error, warning (a format without levels: by the words of the line) |
| `]r` `[r` | next and previous request or response |
| `]g` `[g` | next and previous gap (a stretch without an entry) |
| `]k` `[k` | next and previous message the host's catalog knows |
| `gf` `gF` `g0` | add a filter (level, source, direction, text, correlation id, JSON), drop the last, drop all |
| `gz` | a time range: `00:00-01:00`, `+2h` or `-30m` from the cursor, `m` between the marks |
| `tz` | time as written, in UTC, relative to the first entry |
| `gr` | runs of repeats folded, or every entry |
| `gs` | page source: labelled, all, clickable |
| `m` | mark an entry (two at most), for a host that compares them |
| `q` `g?` | close, show the keys |

Every key can be changed or switched off by the host's settings (`config().keys`, by action name, through
`lib.nvim.bindings.keymap`).

## The host

`create(host)` gives one view: its own buffers, keys and marks. Every field of the host is optional.

| Field | What it is |
| ----- | ---------- |
| `name` | the plugin: namespaces `<name>.logview` and the key register (default `lib`) |
| `notify` | prefix of the messages (default `[log]`) |
| `filetype`, `scheme` | filetype of the buffer and scheme of its name `<scheme>://<path>` (default `logview`) |
| `hl` | prefix of the highlight groups (default `Logview`: `LogviewError`, `LogviewTime`, ...; all linked with `default = true`) |
| `config()` | the settings, read whenever they are needed: `split` (`right`, `left`, `above`, `below`), `collapse`, `time_mode`, `pagesource_mode`, `own_frames`, `delta_ms`, `gap_minutes`, `keys` |
| `edit(path)` | open the original in the current window (default `:edit`; a host that reads packed logs brings its own) |
| `tier_of(text)` | how strongly a line without a level carries a failure (default `lib.lua.logview.tier.of`) |
| `source(label, path, src)` | a stack frame to its source |
| `known` | a catalog of known messages: `load()`, `match(doc, items)`, `ref_lines(item)`; matched entries get a sign and a note at the row's end |
| `timeline(buf, timeline)` | the timeline a snapshot carries |
| `actions`, `order` | actions of the host (`default` key, `desc`, `run(buf)`), or another key or description for one of the view's; their order in the help |
| `on_first_open(buf)`, `on_changed(buf)`, `on_close(buf)` | a reading copy got its buffer, its rows changed, its buffer is going |
| `marked_hint` | what is said when two entries are marked |

```lua
local view = require("lib.nvim.logview").create({
  name = "myplugin",
  filetype = "mylog",
  actions = {
    copy_line = {
      default = "gy",
      desc = "copy the entry's original line",
      run = function(buf)
        local _, entry = view.entry_at(buf, vim.api.nvim_win_get_cursor(0)[1])
        if entry then vim.fn.setreg('"', entry.text) end
      end,
    },
  },
})
```

## The view

`open(doc, opts)` opens or refreshes the reading copy of a doc (`opts`: `tz`, `from`, `to`, `range_tz`, `filter`)
and returns buffer and window. Beside it: `find(path)`, `state(buf)`, `entry_at(buf, lnum)`,
`goto_entry(buf, i)`, `set_range` / `clear_range`, `set_tz`, `toggle_mark` / `marked` / `clear_marks`,
`known_at(buf, lnum)`, `follow(opts)` (below), `snapshot(buf)` (what is shown right now, for an export), `session_state(buf)` (what opens
it again as it is), `run(name)` and `key(name)` for a menu, `close_all()`.

## Following a stream

`follow(opts)` opens a reading copy that grows: the output of a running program, a container's log. The caller
hands in the blocks as they come, cut anywhere; the view shows them in batches.

```lua
local follower = view.follow({
  name = "compose/web",              -- the buffer is logview://compose/web
  max_lines = 5000,                  -- defaults: 5000 lines, 2 MiB, a redraw every 100 ms at most
  on_close = function() job:kill() end,
})
job.on_stdout = function(data) follower.append(data) end
job.on_exit = function() follower.finish() end
```

- **A limit.** The view keeps the last `max_lines` lines and `max_bytes` bytes; the oldest fall out, and a row at
  the top says how many (`… 1200 earlier lines left out`). The kept rows carry the line number they have in the
  stream. A line that never ends is cut at the byte limit.
- **Batches.** `append` only takes the text in; the buffer is redrawn at most every `batch_ms`, and less often when
  a redraw takes long. `flush()` shows what came in at once, `finish()` ends the stream (its last line counts though
  no line feed ends it), `stop()` shows the rest and takes no more.
- **The cursor.** A window whose cursor is on the last row follows the stream. Any other stays on its entry, also
  while rows above it fall out; unfolded entries, the filter, the time range and marks stay as they are.
- **Control sequences never reach the buffer.** Colours, cursor moves, window titles, clipboard writes and links
  are taken out (`lib.lua.logview.ansi`), also where a block ends in the middle of one. Nothing in a stream is
  carried out.
- **A carriage return ends a line.** A progress display that writes over itself (`10%`, `20%`, …) is one line a
  step; a carriage return with its line feed is one end. A line that never ends is cut at the byte limit, between
  two characters.
- **The process is the caller's.** The view starts and stops nothing. `on_close(buf)` says that the buffer is
  going (or that a second `follow` of the same name took it over); closing the window does not end the stream.

## Modules

| Module | What it does |
| ------ | ------------ |
| `view` | the view: buffer, state, keys, jumps, filter, range, marks |
| `render` | one tree row to one buffer line and its highlight spans; the highlight groups |
| `nodes` | the tree nodes of an entry and of its body (stack, JSON, page source) |
| `filter` | the filter stack and its prompt |
| `clock` | the time column in the three modes, distances and gaps between entries |
| `preview` | the first rows as plain lines, without a buffer (the preview of a picker) |
