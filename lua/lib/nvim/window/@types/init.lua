---@meta
---@module 'lib.nvim.window.@types'

---What `nvim_open_win` takes as `border`: a style name, or 1, 2, 4 or 8 pieces round the frame from the top-left
---corner, each a character or `{ char, hl_group }`. For the type of a plugin's `border` option.
---@alias Lib.Window.Border string|(string|[string]|[string, string|integer])[]

---@class Lib.Window.NiceQuitOpts
---@field keys? string[] Normal-mode lhs keys that close the window (default `{ "q", "<Esc>" }`)
---@field force? boolean Discard unsaved changes when closing (default `false`)

---@class Lib.Window.SetTitleOpts
---@field pos? "left"|"center"|"right" `title_pos` for the floating window

---@class Lib.Window.CloseOnFocusLostOpts
---@field events? string[] Autocmd events that count as focus loss (default `{ "WinLeave", "BufLeave" }`)
---@field force? boolean Discard unsaved changes when closing (default `true`)
---@field recheck? boolean Look again on the next loop turn and keep the window when it is current again; the autocmd stays armed (default `false`: one shot)
---@field close? fun(winid: integer) Dismiss the window instead of `nvim_win_close` (it must close the window itself)

---@class Lib.Window.OpenScratchSplitOpts
---@field filetype? string Buffer `filetype`
---@field split? "above"|"below"|"left"|"right" Split direction; default honors 'splitbelow'/'splitright'
---@field modifiable? boolean Keep the buffer modifiable (default `false`, i.e. read-only)

---@class Lib.Window.Tag
---@field set fun(win: integer, tag: string, buf?: integer) Apply `tag` to a window (and optionally its buffer)
---@field get fun(win: integer): string|nil Read the tag previously applied to `win`
---@field find fun(tag: string): integer|nil Find a live content window carrying `tag`

---@class Lib.Window.MakeScratchOpts
---@field lines? string[] Initial buffer content (default empty)
---@field width? number Float width: a value strictly between 0 and 1 is a fraction of `vim.o.columns`, anything larger is cells (so `1` is one cell, not full width). Default sizes to content, clamped to the editor.
---@field height? number Float height: a value strictly between 0 and 1 is a fraction of `vim.o.lines`, anything larger is cells (so `1` is one cell -- what every one-line prompt passes). Default is the line count, clamped to the editor.
---@field relative? "editor"|"cursor"|"win"|"mouse" Anchor for the float (default `"editor"`)
---@field win? integer Anchor window, required when `relative = "win"` (row/col are then offsets from ITS top-left corner -- negative values position outside it, e.g. `col = -width` to sit immediately to its left)
---@field anchor? "NW"|"NE"|"SW"|"SE" Which corner of the float sits at (row, col). Default `"NW"`, except `relative = "cursor"`/`"mouse"` auto-flips to `"SW"` when `"NW"` would not fit above the bottom of the screen -- pass this to opt out of that and force a corner.
---@field row? integer Explicit row; default centers on the editor
---@field col? integer Explicit column; default centers on the editor
---@field border? string|string[] Border style passed to `nvim_open_win` (default: 'winborder' if set, else `"rounded"`)
---@field title? string Float title (only shown with a border)
---@field title_pos? "left"|"center"|"right" `title_pos` for the float title
---@field footer? string Float footer, on the bottom edge of the border; left out without a border (`"none"`, `""`)
---@field footer_pos? "left"|"center"|"right" `footer_pos` for the float footer
---@field focusable? boolean Whether the float is focusable (default `true`)
---@field enter? boolean Focus the new window on creation (default `true`)
---@field zindex? integer Stacking order for the float
---@field filetype? string Buffer `filetype`
---@field modifiable? boolean Keep the buffer modifiable (default `false`, i.e. read-only)
---@field nice_quit? boolean|Lib.Window.NiceQuitOpts Attach `q`/`<Esc>` close behaviour
---@field wo? table<string, any> Window-local option overrides
---@field bo? table<string, any> Buffer-local option overrides

---Fluent wrapper returned by `require("lib.nvim.window").attach(winid)`.
---Call methods with dot syntax; `winid` is bound internally.
---@class Lib.Window.Handle
---@field winid integer
---@field nice_quit fun(opts?: Lib.Window.NiceQuitOpts): boolean
---@field set_title fun(title: string|nil, opts?: Lib.Window.SetTitleOpts): boolean
---@field close_on_focus_lost fun(opts?: Lib.Window.CloseOnFocusLostOpts): integer|nil
---@field center fun(): boolean

---@class Lib.Window.MatchesMod
---@field new fun(): Lib.Window.Matches.Ledger

---@class Lib.Window
---@field nice_quit fun(winid: integer, opts?: Lib.Window.NiceQuitOpts): boolean
---@field set_title fun(winid: integer, title: string|nil, opts?: Lib.Window.SetTitleOpts): boolean
---@field make_scratch fun(opts?: Lib.Window.MakeScratchOpts): integer|nil, integer|nil
---@field max_float_width fun(): integer # The screen-width ceiling `make_scratch` clamps every float's width to -- the value a caller must clamp to before deriving a right-anchored `col` from that same width.
---@field border fun(default: string|string[]): string|string[]|nil # The `border` for `nvim_open_win`: `default`, or nil once 'winborder' is set, so that Neovim uses the option.
---@field close_on_focus_lost fun(winid: integer, opts?: Lib.Window.CloseOnFocusLostOpts): integer|nil
---@field is_border fun(border: any): boolean # Whether `nvim_open_win` takes the value as `border`; stricter about control characters, impossible highlight names and a table without a piece.
---@field center fun(winid: integer): boolean
---@field attach fun(winid: integer): Lib.Window.Handle
---@field is_usable_window fun(winid: integer): boolean # True when winid is a normal, non-floating, non-sidebar window.
---@field target_window fun(opts?: { current_tab_only?: boolean }): integer|nil # Find the first usable normal window, preferring the current one.
---@field ensure_bottom fun(winid: integer): nil # Scroll winid's cursor to the last line of its buffer (retries if the window isn't valid yet).
---@field make_focusable fun(winid: integer): boolean # Flip a floating window's focusable config to true.
---@field force_focus fun(winid: integer): boolean # Make winid focusable (if floating) and switch to it.
---@field reveal_at_bottom fun(winid: integer): boolean # force_focus + ensure_bottom.
---@field open_named_scratch fun(name: string, lines?: string[], opts?: { filetype?: string, split?: "above"|"below"|"left"|"right", size?: integer, modifiable?: boolean }): integer, integer # Find-or-create a named scratch buffer shown in a split; returns bufnr, winid.
---@field open_scratch_split fun(lines?: string[], opts?: Lib.Window.OpenScratchSplitOpts): integer, integer # Open a fresh (non-de-duplicated) scratch buffer in a plain split; returns bufnr, winid.
---@field tag Lib.Window.Tag # Tag/find windows by an arbitrary string via `vim.w[win].custom_tag`.
---@field matches Lib.Window.MatchesMod # Window-local match ledger: `matches.new()` -> named `matchadd` bookkeeping (add/add_pos/remove/clear/clear_all/has/list).
---@field best_target_window fun(opts?: { source_win?: integer, writable?: boolean, current_tab_only?: boolean, switchable?: boolean }): integer|nil # Best window to insert text into: `source_win`, then the alternate window, then the first usable one; each a normal window with a modifiable buffer (unless `writable = false`; `switchable = true`: one that can show another file).
---@field find_by_filetype fun(filetype: string): integer|false # First open window whose buffer has `filetype`, or `false` if none exists.

return {}
