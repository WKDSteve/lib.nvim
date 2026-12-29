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
---@field query? string The words in the prompt at that moment, where the list knows them (the kit and pickers.nvim do; a `location` list of an engine of lib.nvim does not).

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
---@field preview? fun(item: any, surface: table): ({ file?: string, line?: integer, lines?: string[], ft?: string }|nil) Draws into `surface` itself, or returns a description that is drawn for it. `surface.set_lines` is there everywhere; `surface.winid`/`surface.bufnr` only where the list has a preview window (`pick.preview_window()`), not on fzf-lua.
---@field on_move? fun(item: any|nil) The item under the cursor: once when the list is there (after `list` has returned), then whenever it is another one (by `key`), by a key, the mouse or the typed words. nil, once, when no row is left under it (nothing matches); the next row is told again, also the same one. Needs no preview; `preview` itself never gets nil. Not told: a list that opens without a row, anything after the end. On fzf-lua it comes a moment later and starts a short Neovim process per row; not at all with skim.
---@field on_close? fun() The list is gone, however it ended (a choice, a dismissal, an action that closes, `handle.close()`): once, before `on_select`/`on_cancel`. With `location` once per time the list is shown.
---@field selectable? fun(item: any): boolean `false` for headings.
---@field marks? boolean Multi-select with `<Tab>` (default `true`).
---@field mark_key? string One more key (`<C-Space>`) that marks the row and goes to the next one, for a list whose `actions` take `<Tab>`. The engine's own keys stay. An action on the same key wins; without `marks` it does nothing.
---@field title? string
---@field query? string Initial words in the prompt.
---@field actions? table<string, Lib.Pick.Action>
---@field on_select? fun(item: any, sel: Lib.Pick.Selection) Called once, or `on_cancel` is. With `location` once more for every time the engine brings the list back, until `handle.close()`.
---@field on_cancel? fun(how?: string) With `how` (`Lib.Pick.How`) the list was left by a key of the engine that opens the place of a row (`location`): before a file is opened, after the quickfix list is filled. Without it: dismissed.
---@field location? fun(item: any): Lib.Pick.Location|nil Where the item is. Gives the list a preview (unless `preview` is there) and life to the engine's own keys for a split, a tab and the quickfix list. `<CR>` stays `on_select`. Nil: this item is nowhere.
---@field cursor_key? any Open with the cursor on the item with this key.
---@field marked_keys? any[] Open with these keys marked.
---@field engine? Lib.Pick.Engine|Lib.Pick.Engine[] This engine, or the first of an order that is there, and no other. Not served: `nil` and the reason, nothing opens. Without it the provider or the kit answers.

---@class Lib.Pick.Location
---@field file string A real name: nothing in it is expanded. A relative one is taken from the working directory the list was opened in.
---@field lnum? integer 1-based; out of the file: its nearest line.
---@field col? integer 1-based, in bytes.

---What `on_cancel` is told when the engine opened a place.
---@alias Lib.Pick.How "edit"|"split"|"vsplit"|"tab"|"drop"|"tabdrop"|"quickfix"|"loclist"

---@class Lib.Pick.Handle
---@field set_items fun(items: any[], o?: { keep_marks?: boolean, keep_cursor?: boolean, cursor_key?: any })
---@field append fun(batch: any[])
---@field done fun()
---@field set_title fun(title: string)
---@field current fun(): any|nil
---@field marked fun(): any[]
---@field refresh fun()
---@field close fun() Closes without `on_cancel`. Also of a list that is over: no engine brings it back to answer again.
---@field is_closed fun(): boolean

---@class Lib.Pick.AutoOpts
---@field listed? boolean For a plugin with adapters of its own: only an engine that `order` names goes to the front.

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

---What a provider gets for `list`, beside the options of the call.
---@class Lib.Pick.ProviderListOpts: Lib.Pick.ListOpts
---@field resumed? fun(): Lib.Pick.Round|nil, string|nil With `location`: ask it when the engine brings a list back that was answered or dismissed. The callbacks of the new round, with one end of its own; nil: the list stays over, and why, for `closing.answered_before(why)`.

---@class Lib.Pick.Round
---@field on_select fun(item: any, sel: Lib.Pick.Selection)
---@field on_cancel fun(how?: string)

---@class Lib.Pick.Provider
---@field select? fun(items: any[], opts: Lib.Pick.SelectOpts, on_choice: fun(item: any|nil, idx: integer|nil))
---@field files? fun(opts: Lib.Pick.FilesOpts)
---@field grep? fun(opts: Lib.Pick.FilesOpts)
---@field smart? fun(opts: Lib.Pick.FilesOpts)
---@field list? fun(opts: Lib.Pick.ProviderListOpts): Lib.Pick.Handle|nil
---@field builtin? fun(name: string, opts: Lib.Pick.BuiltinOpts): boolean|nil
---@field location? boolean `true`: its `list` knows `location`.
---@field on_move? boolean `true`: its `list` calls `on_move`, as often as it likes: lib.nvim keeps the rules.
---@field engine? fun(): Lib.Pick.Engine|nil The engine the user has chosen for this provider, when it is there; nil for no choice (an "auto" of its own). `pick.auto` asks it. It must not call `pick.auto`.
---@field available? fun(what: string): boolean A provider without it is taken to serve what it has a function for.
---@field serves? fun(engine: Lib.Pick.Engine, op: "list"|"select"): boolean|nil, string|nil Whether `list`/`select` can be answered by this very engine: `true`; `false` and why; `nil` for an engine it does not know (lib.nvim tries itself). A provider without it never gets a call that names an engine. With `opts.engine` (one name) `list` answers `nil` and `select` `false`, both with a reason, when nothing opened.

---A location of `lib.nvim.pick.engines.place`: absolute, in range.
---@class Lib.Pick.Place
---@field file string
---@field lnum? integer
---@field col? integer
---@field host? string The computer it is on when that is none of the user's; `""`: not clear which.

---@class Lib.Pick.PlacePreview
---@field title string
---@field lines string[]
---@field ft? string
---@field line? integer

---Ends the call for `how`, closes the list and calls `run` after `on_cancel`. False: the call was over.
---@alias Lib.Pick.Leave fun(how: string, run?: fun()): boolean

---@class Lib.Pick.Places
---@field at fun(row: integer|nil): Lib.Pick.Place|nil
---@field preview fun(row: integer|nil): Lib.Pick.PlacePreview
---@field reach fun(row: integer|nil, run: fun(loc: Lib.Pick.Place)): boolean For an action that needs the file and does not open it here: `run` at once, after a yes for one on another computer, and never for a no. The question takes the focus: close the list before when `at(row).host` is there. False and a message: no place.
---@field open fun(row: integer|nil, how: string, leave: Lib.Pick.Leave, win?: integer): boolean False and a message: nothing was opened, `leave` was not called.
---@field quickfix fun(rows: integer[], o: { title: string, text: fun(row: integer): string, add?: boolean, win?: integer }, leave: Lib.Pick.Leave): boolean `win`: its location list.

---What the actions of an engine need of a list with places.
---@class Lib.Pick.PlaceCtx
---@field places Lib.Pick.Places
---@field text fun(row: integer): string
---@field title string
---@field leave Lib.Pick.Leave

---@class Lib.Pick.TelescopePlaces: Lib.Pick.PlaceCtx
---@field row fun(entry: table): integer
---@field close fun()

---@class Lib.Pick.SnacksPlaces: Lib.Pick.PlaceCtx
---@field row fun(item: table): integer
---@field close fun(picker: table)

---@class Lib.Pick.FzfPlaces: Lib.Pick.PlaceCtx
---@field rows fun(selected: string[]|nil): integer[]

---What an adapter of `lib.nvim.pick.engines` opens.
---@class Lib.Pick.EngineCall
---@field title string
---@field query? string
---@field cursor? integer The row the cursor opens on.
---@field marks boolean
---@field mark_key? string A key beside the engine's own that marks the row and goes to the next one.
---@field rows { index: integer, shown: string, ordinal: string }[]
---@field keys { key: string, desc: string, run: fun(sel: Lib.Pick.Selection) }[]
---@field choose fun(index: integer|nil, marked: integer[], run?: fun(sel: Lib.Pick.Selection)) A row was chosen, with `run` by a key. Nil: nothing was there to choose.
---@field places? Lib.Pick.Places With `location`.
---@field leave Lib.Pick.Leave
---@field moved? fun(index: integer|nil) With `on_move`: the row under the cursor, as often as the engine likes.
---@field closed fun() The list is gone; a dismissal when nothing was chosen.
---@field reopened fun() The engine shows the list once more, before the user can do anything in it.

---@class Lib.Pick.EngineView
---@field close fun()
---@field current? fun(): integer|nil
---@field marked? fun(): integer[]
---@field query? fun(): string|nil

---@class Lib.Pick.Fake
---@field calls { op: string, args: any[], opts: table, done?: boolean }[]
---@field choose fun(self: Lib.Pick.Fake, idx: integer) Answer the latest `select`.
---@field pick fun(self: Lib.Pick.Fake, item: any) Answer the latest list, files, grep, smart or builtin call.
---@field move fun(self: Lib.Pick.Fake, item: any) Put the cursor of the latest list on `item`.
---@field leave fun(self: Lib.Pick.Fake, how: Lib.Pick.How) End the latest list as a key does that opens the place of a row.
---@field resume fun(self: Lib.Pick.Fake): boolean, string|nil Bring the latest list back, as an engine does. False: it is over for good, and why.
---@field cancel fun(self: Lib.Pick.Fake) Cancel the latest open call.
---@field engines fun(self: Lib.Pick.Fake, state: table<string, boolean|string>) Which engines are there for a call that names one: `true`, or `false` or a reason. One that is not listed is there.
---@field restore fun(self: Lib.Pick.Fake) Unregister it.
