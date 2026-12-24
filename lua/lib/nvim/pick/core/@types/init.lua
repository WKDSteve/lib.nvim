---@meta
---@module 'lib.nvim.pick.core.@types'

---What kind of match a term asks for (fzf's extended search syntax):
--- `fuzzy` `abc`, `exact` `'abc`, `boundary` `'abc'`, `prefix` `^abc`, `suffix` `abc$`, `equal` `^abc$`.
---@alias Lib.Pick.Core.TermType "fuzzy"|"exact"|"boundary"|"prefix"|"suffix"|"equal"

---One word of a query.
---@class Lib.Pick.Core.Term
---@field typ Lib.Pick.Core.TermType
---@field inv boolean `!abc`: the term must not match.
---@field text string The characters to find (lower-cased unless `cs`).
---@field cs boolean Case sensitive (smart case: the word holds an upper-case letter).
---@field normalize boolean Diacritics are ignored (`cafe` finds `café`); off for a word typed with one.
---@field field? string `name:abc`: matched against that field of the item instead of its text.
---@field cps integer[] `text` as code points, folded.
---@field n integer Number of code points.
---@field ascii boolean No code point beyond ASCII.

---Where a query points into a file: `init.lua:12:5`.
---@class Lib.Pick.Core.Location
---@field line integer 1-based.
---@field col? integer 1-based.

---@class Lib.Pick.Core.ParseOpts
---@field fields? string[] Names a term may start with as `name:`; any other `word:` is plain text.
---@field location? boolean Read a trailing `:line[:col]` of a word as a location (for lists of files).
---@field case? "smart"|"ignore"|"respect" Default "smart".
---@field normalize? boolean Ignore diacritics. Default true.
---@field fuzzy? boolean `false`: a bare word is exact and `'word` is fuzzy (fzf `--exact`). Default true.

---A parsed query: every set must match (AND), a set matches when one of its terms does (OR, `a | b`).
---@class Lib.Pick.Core.Query
---@field raw string What was typed.
---@field sets Lib.Pick.Core.Term[][]
---@field empty boolean No term at all: everything matches, in the order it came.
---@field sortable boolean False when every term is inverse: nothing to rank by, the order stays.
---@field location? Lib.Pick.Core.Location
---@field fields string[] The fields the terms name (sorted, without duplicates).
---@field key string Two queries with the same key match and rank the same.

---@class Lib.Pick.Core.MatcherOpts
---@field scheme? "default"|"path" How positions are valued: like `fzf` or like `fzf --scheme=path`. Default "default".
---@field fields? table<string, fun(item: any): string|nil> The text of each field a term may name.

---@class Lib.Pick.Core.Matcher
---@field query Lib.Pick.Core.Query
---@field match fun(self: Lib.Pick.Core.Matcher, text: string, item?: any, wide?: boolean): integer|nil, integer|nil Score and tie-break key (higher is better), or nil when the text does not match.
---@field positions fun(self: Lib.Pick.Core.Matcher, text: string, item?: any): table<string, integer[][]> Matched byte ranges `{ from, to }` (0-based, end exclusive, sorted, merged) per field; the item's own text is the field `"text"`.

---@class Lib.Pick.Core.TopK
---@field push fun(self: Lib.Pick.Core.TopK, idx: integer, score: integer, tie: integer): boolean True when the entry is among the best `k` now.
---@field sorted fun(self: Lib.Pick.Core.TopK): integer[] The kept entries, best first. Not to be changed.
---@field count fun(self: Lib.Pick.Core.TopK): integer
---@field clear fun(self: Lib.Pick.Core.TopK)
---@field k integer

---One unit of background work: do a part of it until `over()` says the time is up.
---Returns true when nothing is left.
---@alias Lib.Pick.Core.Step fun(over: fun(): boolean): boolean

---@class Lib.Pick.Core.SchedulerOpts
---@field budget_ms? number Time one tick may take, shared by all tasks. Default 6.
---@field now? fun(): number Clock in milliseconds (specs). Default `vim.uv.hrtime() / 1e6`.
---@field defer? fun(fn: fun()) Runs `fn` on a later turn of the main loop (specs). Default `vim.schedule`.
---@field on_error? fun(err: string) A step that raised is dropped; default: the error is raised on the main loop.

---@class Lib.Pick.Core.Task
---@field cancel fun(self: Lib.Pick.Core.Task)
---@field done boolean

---@class Lib.Pick.Core.Scheduler
---@field budget_ms number
---@field add fun(self: Lib.Pick.Core.Scheduler, step: Lib.Pick.Core.Step): Lib.Pick.Core.Task
---@field run fun(self: Lib.Pick.Core.Scheduler, task: Lib.Pick.Core.Task, budget_ms?: number): boolean One slice of one task, now. True when it is done.
---@field drain fun(self: Lib.Pick.Core.Scheduler, timeout_ms?: number): boolean Run everything to its end, now. False on a timeout.
---@field idle fun(self: Lib.Pick.Core.Scheduler): boolean
---@field tick fun(self: Lib.Pick.Core.Scheduler) One slice of every task, now. Does nothing when called from a step of a tick.
---@field report fun(self: Lib.Pick.Core.Scheduler, err: any) Report a failure of a caller's function: to `on_error`, else as an error on the main loop.
---@field on_error? fun(err: string)
---@field stats { ticks: integer, last_ms: number, max_ms: number }

---@class Lib.Pick.Core.UpdateInfo
---@field done boolean Every item has been looked at.
---@field matched integer
---@field total integer
---@field generation integer Counts the runs: `set_items`, `set_query`.

---@class Lib.Pick.Core.SessionOpts
---@field text? fun(item: any): string What is matched. Default: the item itself if it is a string, else `item.text`.
---@field fields? table<string, fun(item: any): string|nil> Named fields for `name:word` terms.
---@field scheme? "default"|"path"
---@field location? boolean See Lib.Pick.Core.ParseOpts.
---@field case? "smart"|"ignore"|"respect"
---@field normalize? boolean
---@field fuzzy? boolean
---@field limit? integer How many of the best rows are kept in order (top-K). Default 300; `rows` beyond it re-sorts in slices.
---@field budget_ms? number Time of the slice that runs inside `set_query` / `set_items` / `append`. Default: the scheduler's.
---@field boost? fun(item: any): integer|nil Added to the score of a matching item (frecency); with an empty query it alone ranks.
---@field on_update? fun(info: Lib.Pick.Core.UpdateInfo) After a slice that changed what `rows` answers, and when a run ends.
---@field scheduler? Lib.Pick.Core.Scheduler Default: one shared by every session.
---@field max_text_len? integer Bytes of an item's text that are searched; the rest of a longer text is not looked at. Default 4096, 0: no limit.

---@class Lib.Pick.Core.FilterOpts: Lib.Pick.Core.SessionOpts
---@field timeout_ms? number Give up after this long and answer what was found (third value false). Default: run to the end.

---@class Lib.Pick.Core.Session
---@field set_items fun(self: Lib.Pick.Core.Session, items: any[])
---@field append fun(self: Lib.Pick.Core.Session, batch: any[])
---@field set_query fun(self: Lib.Pick.Core.Session, text: string): Lib.Pick.Core.Query
---@field query fun(self: Lib.Pick.Core.Session): Lib.Pick.Core.Query
---@field rows fun(self: Lib.Pick.Core.Session, from?: integer, to?: integer): any[], integer[] Items and their indices, best first.
---@field count fun(self: Lib.Pick.Core.Session): integer, integer Matched so far, total.
---@field item fun(self: Lib.Pick.Core.Session, idx: integer): any
---@field busy fun(self: Lib.Pick.Core.Session): boolean
---@field positions fun(self: Lib.Pick.Core.Session, idx: integer): table<string, integer[][]>
---@field sync fun(self: Lib.Pick.Core.Session, timeout_ms?: number): boolean Finish the run now. False on a timeout.
---@field close fun(self: Lib.Pick.Core.Session)
