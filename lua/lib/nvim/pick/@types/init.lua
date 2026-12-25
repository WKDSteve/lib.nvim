---@meta
---@module 'lib.nvim.pick.@types'

---One vocabulary for every way of picking, whichever engine answers.

---The engine a call asks for. `native` is pickers.nvim's own list, `kit` the one of lib.nvim, `ui_select` whatever
---`vim.ui.select` is (`select` only).
---@alias Lib.Pick.Engine "telescope"|"fzf-lua"|"snacks"|"native"|"kit"|"ui_select"

---A row of `pick.list` seen by an action or by `on_select`: the picked items, in list order.
---@class Lib.Pick.Selection
---@field current any|nil The item under the cursor.
---@field marked any[] The marked items (may be empty).
---@field items any[] What the caller acts on: the marked items, else `{ current }`.

---@class Lib.Pick.Action
---@field key string Key in the prompt (insert and normal mode).
---@field desc? string
---@field fn fun(sel: Lib.Pick.Selection, handle: Lib.Pick.Handle)
---@field close? boolean `false` keeps the list open (default `true`: the list closes first, then `fn` runs, and neither `on_select` nor `on_cancel` is called).

---@class Lib.Pick.ListOpts
---@field items any[]|fun(emit: fun(batch: any[], last?: boolean)) Items, or a producer that streams batches; `emit(batch, true)` (or `handle.done()`) ends the stream. A producer may return a function that stops it.
---@field key? fun(item: any): any Identity of an item: the cursor and the marks survive `set_items` by it (default: the item itself). Never the text.
---@field text? fun(item: any): string What the typed words are matched against.
---@field format? fun(item: any): (string|{ [1]: string, [2]?: string }[]) Chunks `{ text, highlight }`.
---@field preview? fun(item: any, surface: table): ({ file?: string, line?: integer, lines?: string[], ft?: string }|nil) Draws into `surface` itself, or returns a description that is drawn for it.
---@field selectable? fun(item: any): boolean `false` for headings.
---@field marks? boolean Multi-select with `<Tab>` (default `true`).
---@field title? string
---@field query? string Initial words in the prompt.
---@field actions? table<string, Lib.Pick.Action>
---@field on_select? fun(item: any, sel: Lib.Pick.Selection) Called once, or `on_cancel` is.
---@field on_cancel? fun()
---@field cursor_key? any Open with the cursor on the item with this key.
---@field marked_keys? any[] Open with these keys marked.
---@field engine? Lib.Pick.Engine|Lib.Pick.Engine[] This engine, or the first of an order that is there, and no other. Not served: `nil` and the reason, nothing opens. Without it the provider or the kit answers.

---@class Lib.Pick.Handle
---@field set_items fun(items: any[], o?: { keep_marks?: boolean, keep_cursor?: boolean, cursor_key?: any })
---@field append fun(batch: any[])
---@field done fun()
---@field set_title fun(title: string)
---@field current fun(): any|nil
---@field marked fun(): any[]
---@field refresh fun()
---@field close fun() Closes without `on_cancel`.
---@field is_closed fun(): boolean

---@class Lib.Pick.SelectOpts
---@field prompt? string
---@field format_item? fun(item: any): string
---@field initial_index? integer
---@field engine? Lib.Pick.Engine|Lib.Pick.Engine[] As in `Lib.Pick.ListOpts`; not served: `false` and the reason.
---@field respect_override? boolean `kit.select` hands over to a replaced `vim.ui.select` (the kit only).
---@field relative? string Where `kit.select` opens: `"cursor"` (default), `"editor"`, ... (the kit only).

---@class Lib.Pick.FilesOpts
---@field roots? string[] Default: the working directory.
---@field query? string
---@field prompt? string
---@field hidden? boolean
---@field glob? string Syntax of `lib.nvim.fs.path_glob`; an invalid one warns and calls `on_cancel` (fallback).
---@field on_select? fun(item: { file: string, lnum?: integer, col?: integer, text?: string }, sel: Lib.Pick.Selection)
---@field on_cancel? fun()

---@class Lib.Pick.BuiltinOpts
---@field on_confirm? fun(value: any, item: any)
---@field on_cancel? fun()
---@field query? string

---@class Lib.Pick.Provider
---@field select? fun(items: any[], opts: Lib.Pick.SelectOpts, on_choice: fun(item: any|nil, idx: integer|nil))
---@field files? fun(opts: Lib.Pick.FilesOpts)
---@field grep? fun(opts: Lib.Pick.FilesOpts)
---@field smart? fun(opts: Lib.Pick.FilesOpts)
---@field list? fun(opts: Lib.Pick.ListOpts): Lib.Pick.Handle|nil
---@field builtin? fun(name: string, opts: Lib.Pick.BuiltinOpts): boolean|nil
---@field available? fun(what: string): boolean A provider without it is taken to serve what it has a function for.
---@field serves? fun(engine: Lib.Pick.Engine, op: "list"|"select"): boolean|nil, string|nil Whether `list`/`select` can be answered by this very engine: `true`; `false` and why; `nil` for an engine it does not know (lib.nvim tries itself). A provider without it never gets a call that names an engine. With `opts.engine` (one name) `list` answers `nil` and `select` `false`, both with a reason, when nothing opened.

---What an adapter of `lib.nvim.pick.engines` opens.
---@class Lib.Pick.EngineCall
---@field title string
---@field query? string
---@field cursor? integer The row the cursor opens on.
---@field marks boolean
---@field rows { index: integer, shown: string, ordinal: string }[]
---@field keys { key: string, desc: string, run: fun(sel: Lib.Pick.Selection) }[]
---@field choose fun(index: integer|nil, marked: integer[], run?: fun(sel: Lib.Pick.Selection)) A row was chosen, with `run` by a key. Nil: nothing was there to choose.
---@field closed fun() The list is gone; a dismissal when nothing was chosen.

---@class Lib.Pick.EngineView
---@field close fun()
---@field current? fun(): integer|nil
---@field marked? fun(): integer[]
---@field query? fun(): string|nil

---@class Lib.Pick.Fake
---@field calls { op: string, args: any[], opts: table, done?: boolean }[]
---@field choose fun(self: Lib.Pick.Fake, idx: integer) Answer the latest `select`.
---@field pick fun(self: Lib.Pick.Fake, item: any) Answer the latest list, files, grep, smart or builtin call.
---@field cancel fun(self: Lib.Pick.Fake) Cancel the latest open call.
---@field engines fun(self: Lib.Pick.Fake, state: table<string, boolean|string>) Which engines are there for a call that names one: `true`, or `false` or a reason. One that is not listed is there.
---@field restore fun(self: Lib.Pick.Fake) Unregister it.
