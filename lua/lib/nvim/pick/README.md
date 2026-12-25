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
  on_select = function(t, sel) vim.cmd.edit(t.path) end,
  on_cancel = function() end,
})
-- h.set_items(items, {keep_marks}), h.append(batch), h.done(), h.set_title(t),
-- h.current(), h.marked(), h.refresh(), h.close(), h.is_closed()

pick.builtin("git_branches", { on_confirm = function(value) end, query = "" })
pick.available("files")        -- quiet, never an error; pick.available() names the engine ("kit" without one)
```

`sel` (in `on_select` and actions) is `{ current, marked, items }`: `items` is
the marked items, else the current one.

### Without a provider

| call | answered by |
| --- | --- |
| `select` | `kit.select` |
| `list` | `kit.picker` (item mode: marks, `set_items` keeps cursor and marks, preview) |
| `files`, `smart` | `fs.fast` into a `kit.picker` list (`smart` is `files`: ranking by use needs an engine) |
| `files` with `glob` | the syntax of [`fs.path_glob`](../fs/path_glob/README.md), without `/` at any depth; an invalid one warns, opens nothing and calls `on_cancel` |
| `grep` | `rg --vimgrep` (argv) into a list; the typed words filter the hits; without `query` it asks first |
| `builtin` | `buffers`, `recent`, `command_history`, `colorschemes`; any other name returns `false` |

### Providers

```lua
local off = pick.register("pickers", {
  select = function(items, opts, on_choice) end,
  files = function(opts) end, grep = function(opts) end, smart = function(opts) end,
  list = function(opts) return handle end,
  builtin = function(name, opts) return true end,   -- false/nil: the fallback tries
  available = function(what) return true end,       -- optional
})
```

A provider holds only what it can serve. The last registration answers. A
provider function that throws is reported once and the fallback answers. A
provider handle without `set_items` gets a list that closes and **reopens in the
same place** (`cursor_key`, `marked_keys` in the options it receives).

### Tests and health

`pick.testing.fake()` registers a recording stand-in: `fake.calls`,
`fake:choose(idx)`, `fake:pick(item)`, `fake:cancel()`, `fake:restore()`. No
`package.loaded` hacks.

`pick.health(vim.health, "myplugin")` writes a section for `:checkhealth`.

### Note on `kit.select`

`kit.select.open` takes `items` or `selection` and `title` or `message`
(canonical: `items`, `title`); both spellings keep working, so nothing breaks.
