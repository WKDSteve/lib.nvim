# lib.nvim.pick

---

## Overview

`lib.nvim.pick` is one way to pick something, whichever engine answers. It is
always there (`lib.nvim` is a dependency of its consumers anyway), so a
consumer needs no `pcall(require, ...)` and no second code path for "no picker
installed".

Without a provider the calls are answered by `lib.nvim.ui.kit` (`kit.select`,
`kit.picker`) and `lib.nvim.fs.fast`. A picker plugin (pickers.nvim) registers
itself as the **provider** and takes over the calls it can serve.

Types: [`@types/init.lua`](@types/init.lua).

* **one vocabulary**: `roots`, `query`, `prompt`, `key`, `preview`,
  `on_select`, `on_cancel`; translating it to an engine's option names is the
  provider's job, never the consumer's
* **identity is the `key`**, never the text: equal texts stay apart, the cursor
  and the marks survive `set_items`
* **every open call ends once**: `on_select` or `on_cancel` (`select`: one
  `on_choice`, `(nil, nil)` on a dismissal). `handle.close()` is silent, and so
  is a closing action (`close` not `false`): the action has handled it
* **processes take argv arrays**, never shell strings

---

## API

```lua
local pick = require("lib.nvim.pick")

-- vim.ui.select contract: original item and index, (nil, nil) on a dismissal
pick.select(branches, { prompt = "Branch", format_item = function(b) return b.name end }, function(b, idx)
  if b then checkout(b) end
end)

-- files / grep / smart: one call
pick.files({ roots = { root }, query = "init", hidden = false, glob = "*.lua", on_select = open })
pick.grep({ roots = { root }, glob = "*.md", query = word, on_select = function(hit) goto(hit.file, hit.lnum) end })

-- a list with a handle
local h = pick.list({
  title = "Tasks",
  items = load_tasks,                  -- a table, or fn(emit) that streams: emit(batch, last?)
  key = function(t) return t.id end,
  text = function(t) return t.title end,
  format = function(t) return { { t.status, "Comment" }, { " " .. t.title } } end,
  preview = function(t) return { file = t.path } end,    -- or { lines =, ft = }, or draw into `surface`
  actions = { done = { key = "<M-d>", close = false, fn = function(sel) mark_done(sel.items) h.set_items(load_tasks()) end } },
  on_select = function(t, sel) require("lib.nvim.buffer.open_literal")(t.path) end,
  on_cancel = function() end,
})
-- h.set_items(items, {keep_marks}), h.append(batch), h.done(), h.set_title(t),
-- h.current(), h.marked(), h.refresh(), h.close(), h.is_closed()

-- A preview that draws itself (an image, say) needs a window: `surface.winid`, `surface.bufnr`.
-- fzf-lua draws its preview outside the editor, so ask first; `on_close` is where it is taken away again.
if pick.preview_window() then
  pick.list({ items = files, preview = draw_in_window, on_close = clear_overlay, on_select = show })
end

-- `on_move` follows the cursor, with or without a preview: show a colour scheme while the user looks for one.
pick.list({
  items = schemes,
  on_move = function(scheme) -- nil: nothing matches what is typed
    if scheme then apply(scheme) end
  end,
  on_select = keep,
  on_cancel = put_back,
})

pick.builtin("git_branches", { on_confirm = function(value) end, query = "" })
pick.available("files")        -- quiet, never an error; pick.available() names the engine ("kit" without one)
```

`on_move(item)` is told the item under the cursor once the list is there (always
after `list` has returned, so the handle can be used in it), then whenever it is another one (by `key`): by a key, the
mouse or the typed words. When nothing matches what is typed any more it is told
`nil`, once, and the next row again, also the same one: `preview` gets no `nil`,
so what it has drawn itself (a picture) goes away here. It is not told for a list
that opens without rows, nor after the end of the list. fzf-lua reports it a
moment later: fzf can only run a command for it,
so every row the cursor passes starts a short Neovim process, as each preview of
fzf-lua does. With skim (`fzf_bin = "sk"`) it is never told. A provider that does not know it stays
silent: `pick.available("on_move")` says so before.

`mark_key = "<C-Space>"` is one more key that marks the row and goes to the next
one, for a list whose own action takes `<Tab>`. The keys of the engine stay as
they are. An action on the same key wins, and with `marks = false` it does
nothing. A provider that does not know it leaves it out. On fzf-lua it has to be a
key that fzf has a name for and that the terminal passes on.

`sel` (in `on_select` and actions) is `{ current, marked, items, query }`:
`items` is the marked items, else the current one; `query` is what stands in the
prompt then, where the list knows it (to open another list with the same words).

### Places: `location`

`location(item)` says where an item is: `{ file =, lnum =, col = }` (both from 1,
`col` in bytes) or nil. The list then has a preview of the file at that line, and
the engine's own keys for a split, a tab and the quickfix list work on its rows.
`<CR>` stays `on_select`.

```lua
pick.list({
  engine = "telescope",
  title = "Symbols",
  items = symbols,
  format = function(s) return s.name end,
  location = function(s) return { file = s.path, lnum = s.line } end,
  on_select = function(s) jump(s) end,
  on_cancel = function(how) if not how then notify("nothing chosen") end end,
})
```

* **The end of the call.** Such a key ends it like a dismissal, with one call of
  `on_cancel`, which is told how: `"split"`, `"vsplit"`, `"tab"`, `"edit"`,
  `"drop"`, `"tabdrop"`, `"quickfix"`, `"loclist"`. A real dismissal has no
  argument. `on_select` is not called: lib.nvim opens the file itself, after
  `on_cancel`; the quickfix list is filled before it. An `on_cancel` that opens
  another list has to look at `how` first.

  A caller that goes back to another list on a dismissal, and not after a split
  or the quickfix key:

  ```lua
  local function open_symbols(file)
    pick.list({
      title = file.name,
      items = file.symbols,
      format = function(s) return s.name end,
      location = function(s) return { file = file.path, lnum = s.line } end,
      on_select = function(s) jump(s) end,
      on_cancel = function(how)
        release(file) -- in every case: the list is over
        if how then
          return -- "vsplit", "quickfix", ...: the user is where they wanted to go
        end
        open_files() -- dismissed: one list back
      end,
    })
  end
  ```

  What belongs to the end of the list (a timer, a mark, a saved view) stays in
  front of the question for `how`. What takes the focus or puts the cursor back
  comes behind it: the file opens in the window that is current after
  `on_cancel`.
* **The keys are the engine's**, also where the user has put them elsewhere:
  the actions are taken over, not the keys. A key in `actions` of the call wins.

  | | split, tab | quickfix and location list |
  | --- | --- | --- |
  | telescope | every `select_*` and `file_*` action, the row under the cursor | `send_*`, `add_*`, `smart_*`: marked or all shown rows |
  | snacks | `split`, `vsplit`, `tab`, `drop`, `jump`, the row under the cursor | `qflist`, `qflist_all`, `loclist`: marked or all shown rows |
  | fzf-lua | the keys of `actions.files` for a split, a tab; the first of marked rows | the keys for them there: marked rows, else the one under the cursor |
  | kit | none, a preview only | none |

* **The file is a real name**: nothing in it is expanded, a leading `~/` neither.
  A relative one is taken from the working directory the list was opened in. No
  engine is handed it. A line or column out of the file is the nearest one.
* **A file on another computer** ([`fs.foreign_host`](../fs/foreign_host/README.md);
  the computer of the working directory and of the current file is none) is not
  looked at by the preview, which says so, and is left out of a quickfix list,
  with a message. A key for a split asks first. While the question is open, the
  user may go on: when the window is gone or shows something else, nothing opens.
* **Nothing to open** (no place, a file that is not there): a message, and the
  list stays. fzf is gone by then: there the call is dismissed.
* **Brought back** by its engine (`:Telescope resume`, `Snacks.picker.resume()`,
  `:FzfLua resume`), such a list answers again, so one hit after the other can be
  opened. Every showing is a round with exactly one end: one `on_select`, one
  `on_cancel(how)` or one action. A second answer in the same round reaches
  nobody. A callback that gives something back (a timer, a mark, a saved view)
  has to stand being called again without it.

  A caller that takes one answer and no more says `handle.close()`, in its
  callback or later: closed by its caller, a list stays over. So does one that
  `set_items` has replaced, and one whose window is closed from which it was
  opened: the user is told, and nothing is done. Relative names still count from
  the working directory of the first opening, and a file on another computer is
  asked about each time.
  With fzf-lua this needs commit 029a162a (2026-06-28) or newer: with one of April
  2026 the list brought back ends at once. `:checkhealth lib` says when the
  installed one is older.
* **Without `location`** the engine's actions for a split, a tab and the quickfix
  list open and list nothing in telescope: they say so, and the list stays (it
  used to open a file named like the text of the row). In snacks the quickfix and
  location list do the same, and a key for a split or a tab is `<CR>`. fzf-lua has
  none of these keys then.
* `preview` of the call, where it can be had, takes the place of this one.
* A provider that knows it has `location = true`; with another one the option
  counts for nothing. `pick.available("location")` says so beforehand.

### A named engine

`list` and `select` take `engine`: one name, or a list in the order of
preference. Exactly that engine answers, or the first of the list that is
there; no other one stands in.

```lua
local handle, why = pick.list({ engine = "telescope", items = items, on_select = open })
if not handle then notify("no list: " .. why) end

local opened, reason = pick.select(items, { engine = { "snacks", "kit" }, relative = "editor" }, use)

pick.serves("fzf-lua")             -- true, or false and why; opens nothing (for a :checkhealth)
pick.serves({ "snacks", "native" }, "select")
```

| name | what it is |
| --- | --- |
| `telescope`, `fzf-lua`, `snacks` | the picker plugin: through pickers.nvim when it is the provider, else through a small adapter of lib.nvim |
| `native` | pickers.nvim's own list; only with pickers.nvim |
| `kit` | `kit.picker` / `kit.select`; for `select`, `relative` and `respect_override` are passed on to it |
| `ui_select` | whatever `vim.ui.select` is; `select` only |

* **Not served** (not installed, unknown, asked for something it does not have):
  nothing opens, **no callback runs**, `list` returns `nil` and `select` `false`,
  both with the reason. Of a list the reason names every engine.
* **An engine that is there and raises while it opens ends the search**: its
  windows are closed, the error is the reason, the next one is not tried. When
  that happens later, as the list opens again after `set_items`, the call has
  been answered already: it ends with a warning and `on_cancel`.
* Without `engine` everything is as described in the rest of this file.
* A lib.nvim without `pick.serves` ignores `engine`: check
  `type(pick.serves) == "function"` before you rely on it.

The adapters of lib.nvim have the title, query, cursor row, marks, actions that
close the list, and `text` beside `format`. `set_items` opens the list again:
cursor and typed words stay, marks are gone. They have **no** preview but that of
a [`location`](#places-location), no items
from a producer, no `selectable`, no `marked_keys` and no action with
`close = false`: such a call is not served without pickers.nvim, and the reason
says so. fzf-lua matches the shown text only (`text` does not count beside a
`format`), and while its list is open `current()` is `nil` and `marked()` empty;
after `set_items` its cursor starts at `cursor_key` or the first row and the
typed words are gone.

`on_select`, `on_cancel` and an action run when the list is gone and its mode is
over: in Normal mode, the cursor of the window behind where it was (telescope
opened from Insert mode: one to the left, as after `<Esc>`). `:startinsert`
there goes on. A provider with adapters of its own finds both parts in
`lib.nvim.pick.engines.closing`: `keep_cursor()` right before a prompt in Insert
mode is closed, `after_terminal(fn)` for a list in a terminal.

A list opened over an open one closes that on telescope and fzf-lua, which is a
dismissal of it (`on_cancel`); on snacks and in lib.nvim's own list it waits
behind the new one. Each of them ends once. fzf-lua itself would build the
second into the window of the first and drop its end: a provider with an adapter
of its own calls `require("lib.nvim.pick.engines.fzf_lua").close_open()` before
it opens one.

A list that is over can be brought back by its engine (`:Telescope resume`,
`Snacks.picker.resume()`, `:FzfLua resume`). It has had its end: a second choice
or key reaches no callback, and the user is told to open the list anew. Only a
list with [`location`](#places-location) answers again. A provider that ends its
calls itself says it with
`require("lib.nvim.pick.engines.closing").answered_before(why)`, and asks
`opts.resumed()` first where `list` has got one: the callbacks of the new round,
or nil and why.

### The engine of a plugin set to "auto"

A plugin with an `engine` option of its own lets `"auto"` follow the engine the
user has chosen for pickers.nvim:

```lua
local order = { "telescope", "fzf-lua" } -- the plugin's own order
if config.engine == "auto" and type(pick.auto) == "function" then
  order = pick.auto(order)               -- e.g. { "snacks", "telescope", "fzf-lua" }
end
pick.list({ engine = order, items = items, on_select = open })
```

`pick.auto(order, opts)` gives a new list with that engine in front and `order`
behind it (`order` itself is not changed). A plugin with adapters of its own
passes `{ listed = true }`: an engine that `order` does not name then counts for
nothing.

It asks the provider that has registered itself (its `engine` field) and loads
nothing for that. No provider, no `engine`, one that raises, nil or a name that
is none of the table above: `order` comes back as it is, without a message. An
engine named in the plugin's own configuration goes first: do not ask then. A
lib.nvim without `pick.auto` keeps the plugin's own order.

### Without a provider

| call | answered by |
| --- | --- |
| `select` | `kit.select` |
| `list` | `kit.picker` (item mode: marks, `set_items` keeps cursor and marks, preview) |
| `files`, `smart` | `fs.fast` into a `kit.picker` list (`smart` is `files`: ranking by use needs an engine) |
| `files` with `glob` | the syntax of [`fs.path_glob`](../fs/path_glob/README.md), without `/` at any depth; an invalid one warns, opens nothing and calls `on_cancel` |
| `grep` | `rg --vimgrep` (argv) into a list of at most 5000 hits; the typed words filter them; without `query` it asks first |
| `builtin` | `buffers`, `recent`, `command_history`, `colorschemes`; any other name returns `false` |

### Providers

```lua
local off = pick.register("pickers", {
  select = function(items, opts, on_choice) end,
  files = function(opts) end, grep = function(opts) end, smart = function(opts) end,
  list = function(opts) return handle end,
  builtin = function(name, opts) return true end,   -- false/nil: the fallback tries
  available = function(what) return true end,       -- optional
  location = true,                                  -- optional: its `list` knows `location`
  on_move = true,                                   -- optional: its `list` calls `on_move`, as often as it likes
  engine = function() return "snacks" end,          -- optional: the engine the user has chosen; nil for none
  serves = function(engine, op) return true end,    -- optional: false and why; nil for a name it does not know
})
```

With `serves`, `list` and `select` get calls with `opts.engine`, always one
name. They open that engine or return `nil`/`false` and why. A provider without
`serves` never sees such a call: lib.nvim answers it itself.

A provider with adapters of its own finds the places of the rows in
`lib.nvim.pick.engines.place`, and what an engine does with them in
`place_actions` and the preview beside it of `lib.nvim.pick.engines.telescope`,
`.snacks` and `.fzf_lua`. For actions of its own a place has `at(row)`, the name
and the line by their text alone (to copy it), and `reach(row, run)`, which asks
before `run` gets to a file on another computer.

A provider holds only what it can serve. The last registration answers. A
provider function that throws is reported with a warning and the fallback answers. A
provider handle without `set_items` gets a list that closes and **reopens in the
same place** (`cursor_key`, `marked_keys` in the options it receives).

### Tests and health

`pick.testing.fake()` registers a recording stand-in: `fake.calls`,
`fake:choose(idx)`, `fake:pick(item)`, `fake:cancel()`, `fake:move(item)`, `fake:leave("vsplit")` (a
key that opens the place of a row), `fake:resume()` (the engine brings the list
back), `fake:restore()`. No
`package.loaded` hacks. Every engine is there for it, unless
`fake:engines({ telescope = "not installed" })` says otherwise; the name that
answered is in `fake.calls[n].opts.engine`.

`pick.health(vim.health, "myplugin")` writes a section for `:checkhealth`; a
third argument (`{ "telescope", "snacks" }`) adds a line per engine.

### Note on `kit.select`

`kit.select.open` takes `items` or `selection` and `title` or `message`
(canonical: `items`, `title`); both spellings keep working, so nothing breaks.
