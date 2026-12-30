---@meta
---@module 'lib.lua.logview.@types'
--- Type declarations of the log reading copy (`lib.lua.logview`).
---
--- Runtime no-op: one place for LuaLS to resolve the `Lib.Logview.*` names from.

--- One entry as `core.entries.cut` returns it: the start line plus its continuation lines.
---@class Lib.Logview.RawEntry
---@field src integer  first original line (1-based)
---@field src_end integer  last original line
---@field head string  the start line
---@field cont string[]  the continuation lines
---@field cont_src? integer[]  a format with `stream`: the original line of each continuation line
---@field orphan? boolean  a line before the first start (no format applies)

---@alias Lib.Logview.Level "trace"|"debug"|"info"|"warn"|"error"|"fatal"

--- One parsed entry of the reading copy.
---@class Lib.Logview.Entry
---@field src integer  first original line
---@field src_end integer  last original line
---@field t_ms? integer  milliseconds since 1970: UTC when the format writes a zone, else as written
---@field offset_min? integer  UTC offset the text writes, in minutes (nil: no zone written, `t_ms` is as written)
---@field zulu? boolean  the zone is written as `Z`: UTC, not the clock of a machine
---@field zone_assumed? boolean  a merge read the time on a zone nobody wrote (`merge.place_zoneless`): `offset_min` is that zone
---@field dated? boolean  false: the time has no date (neither in the text nor in the file name)
---@field clock_ms? integer  an undated time (`dated = false`): milliseconds since midnight of the written clock
---@field file? integer  index in `doc.files` of the log the entry comes from (merged view)
---@field time? string  the time as shown (`07:59:21.693`)
---@field kind string  short tag of the entry (`REQ`, `RESP`, `SETUP`, `ERR`, ...)
---@field dir? "request"|"response"  the entry opens or closes an HTTP request (`]r`)
---@field level? Lib.Logview.Level
---@field source? string  who wrote the line: logger, class, method, thread (`HTTP`, `WD Proxy`)
---@field text string  the one-line summary shown on the head row
---@field corr? table<string, string>  correlation ids (`sessionId`, ...)
---@field body? Lib.Logview.Body[]  what the entry unfolds to; nil = nothing to unfold
---@field note? string  a parse problem worth showing (invalid JSON, cut line)
---@field resp_src? integer  original line of the response folded into a request entry
---@field dur_ms? integer  how long a request took (request to response), for the timeline's slow requests
---@field rep? Lib.Logview.Repeat  set on the row standing for a folded run of repeats
---@field media? Lib.Logview.MediaRef  a screenshot or a transcript cue in a merge (`core.media`): its file

--- The file behind a media entry of a merge (`core.media`).
---@class Lib.Logview.MediaRef
---@field path string  the image, or the transcript file
---@field kind "image"|"transcript"
---@field from? "name"|"exif"  where an image's time came from
---@field video? string  a transcript: the video's file name

--- A run of repeated entries folded into one row (`core.collapse`).
---@class Lib.Logview.Repeat
---@field n integer  entries in the run
---@field first integer  position of the run's first entry in the list folded (`doc.entries`)
---@field t_first? integer
---@field t_last? integer
---@field time_first? string
---@field time_last? string
---@field members integer[]  original line of every entry of the run
---@field passes? integer  a block (`collapse.blocks`): how often the pass repeats; `n` counts every entry
---@field cycle? { pos: integer, e: Lib.Logview.Entry }[]  a block: the elements of its first pass

--- A part of an entry's body, decoded only when the entry is unfolded.
---@class Lib.Logview.Body
---@field kind "json"|"pagesource"|"lines"|"stack"|"tree"
---@field label string  the row that stands for the part (`request {…}`, `response · page source`)
---@field src integer  original line of this part (the response of a request/response pair has its own)
---@field value any  `json`: the decoded value; `pagesource`: the XML text; `lines`: string[];
---  `stack`: `{ lines = string[], one_line?: boolean, srcs?: integer[] }`, the message and
---  its continuation (`lines[k]` is original line `srcs[k]` when `srcs` is set, else
---  `src + k - 1`; `one_line`: all of it stands on line `src`, a JSON event's exception),
---  parsed into a tree by `core.stack` on unfold
---@field srcs? integer[]  `lines`: the original line of each line (else every line is at `src`)

--- A row of a `tree` body (a report section's grouped list): label, original line,
--- the rows it unfolds to.
---@class Lib.Logview.TreeItem
---@field label string
---@field src integer
---@field hl? string
---@field children? Lib.Logview.TreeItem[]

--- One field of a file header (`Release` = `24.2.215.0`).
---@class Lib.Logview.HeaderField
---@field key string
---@field value string
---@field src? integer  original line it was read from

--- A log format of the register.
---@class Lib.Logview.Format
---@field id string
---@field label string
---@field detect fun(head: string[], filename: string): number  confidence 0..1
---@field is_start fun(line: string): boolean
---@field parse fun(raw: Lib.Logview.RawEntry, ctx?: Lib.Logview.ParseCtx): Lib.Logview.Entry
---@field stream? fun(line: string): string|nil  interleaved writers: who wrote the line (`core.entries.cut`)
---@field has_levels? boolean  entries carry a level; without, `]e`/`]w` fall back to `core.tier`
---@field media? boolean  screenshots or a transcript of a merge (`core.media`), not a log
---@field finish? fun(entries: Lib.Logview.Entry[]): Lib.Logview.Entry[]  pairs, merges
---@field builtin? boolean  registered as a format (`registry.register`, `registry.BUILTIN`); false: compiled from a spec (`registry.resolve`)
---@field header? fun(lines: string[], ctx: Lib.Logview.ParseCtx): Lib.Logview.HeaderField[]|nil  the file header (versions, `Log level`) from the first `core.header.LINES` lines
---@field kind? "log"|"report"  report: a document of sections, not a log of entries
---@field sections? fun(lines: string[], ctx: Lib.Logview.ParseCtx): Lib.Logview.Entry[]  a report's sections, each an entry (head row + unfoldable body); replaces cutting by `is_start`

--- A format as `log_view.formats` declares it: a whole format, or the fields that
--- replace those of a built-in with the same `id`.
---@class Lib.Logview.FormatSpec
---@field id string
---@field label? string
---@field enabled? boolean  false: the format takes part in no detection
---@field detect? fun(head: string[], filename: string): number
---@field is_start? fun(line: string): boolean
---@field start? string  Lua pattern of an entry's first line (instead of `is_start`)
---@field time? string  Lua pattern whose first capture is the entry's timestamp
---@field level? string  Lua pattern whose first capture is the entry's level (`ERROR`, `WRN`, ...)
---@field parse? fun(raw: Lib.Logview.RawEntry): Lib.Logview.Entry
---@field finish? fun(entries: Lib.Logview.Entry[]): Lib.Logview.Entry[]
---@field header? fun(lines: string[], ctx: Lib.Logview.ParseCtx): Lib.Logview.HeaderField[]|nil

--- What a format's `parse` knows besides the entry.
---@class Lib.Logview.ParseCtx
---@field filename string  the file's base name (the date of a time-only notation)

--- A parsed log file.
---@class Lib.Logview.Doc
---@field path string
---@field format Lib.Logview.Format
---@field known boolean  false: no format matched, the lines are shown as they are
---@field confidence? number  the format's detection score, 0..1 (nil for `raw`)
---@field lines integer  original line count
---@field bytes integer
---@field entries Lib.Logview.Entry[]  for a report: its sections
---@field files? Lib.Logview.DocFile[]  the logs of a merged view (`merge.build`); `path` is then a key, not a file
---@field header? Lib.Logview.HeaderField[]  the file header, read once (`core.header`)
---@field report? boolean  the format is a report: `entries` are sections
---@field undated? Lib.Logview.Undated  a merged view: logs whose times have no date, and the day they were put on
---@field zoneless? Lib.Logview.Zoneless  a merged view: logs whose times have no zone, and how they were read
---@field left_out? { lines: integer, bytes: integer, max_lines: integer, max_bytes: integer }  a followed stream past its limit: what is no longer in the doc (`lib.nvim.logview`, `follow`)

--- Logs of a merged view whose times have no date (`core.merge`).
---@class Lib.Logview.Undated
---@field day_ms integer  the day they were put on (UTC midnight, ms since 1970)
---@field dated boolean  false: no log of the merge has a date, the day is 1970-01-01
---@field files integer[]  indexes in `doc.files`
---@field entries integer  undated entries in all

--- The zone of logs that write none, in minutes: by the log's path, `*` for all of them.
---@alias Lib.Logview.Zones table<string, integer>

--- Logs of a merged view whose times have no zone (`merge.place_zoneless`).
---@class Lib.Logview.Zoneless
---@field logs Lib.Logview.ZonelessLog[]
---@field offsets integer[]  the different offsets the logs write, ascending (`Z` is none)

---@class Lib.Logview.ZonelessLog
---@field file integer  index in `doc.files`
---@field offset_min? integer  the zone it was read on; nil: as written, as if it were UTC
---@field by "given"|"assumed"|"none"  who said so

--- One log of a merged view.
---@class Lib.Logview.DocFile
---@field path string
---@field tag string  short name shown in the source column
---@field format Lib.Logview.Format
---@field known boolean
---@field lines integer
---@field entries integer

return {}
