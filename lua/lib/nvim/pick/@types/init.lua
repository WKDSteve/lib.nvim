---@meta
---@module 'lib.nvim.pick.@types'

---One vocabulary for every way of picking, whichever engine answers.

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

---@class Lib.Pick.Fake
---@field calls { op: string, args: any[], opts: table, done?: boolean }[]
---@field choose fun(self: Lib.Pick.Fake, idx: integer) Answer the latest `select`.
---@field pick fun(self: Lib.Pick.Fake, item: any) Answer the latest list, files, grep, smart or builtin call.
---@field cancel fun(self: Lib.Pick.Fake) Cancel the latest open call.
---@field restore fun(self: Lib.Pick.Fake) Unregister it.
