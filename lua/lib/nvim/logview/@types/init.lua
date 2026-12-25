---@module 'lib.nvim.logview.@types'
--- Type declarations of the log reading copy as a view (`lib.nvim.logview`).
---
--- Runtime no-op: one place for LuaLS to resolve the `Lib.Logview.View.*` names from; the types of the pure
--- core (`Lib.Logview.*`) are in `lib.lua.logview.@types`.

--- A tree node of the reading copy: `lib.nvim.tree`'s node plus highlight spans of its label.
---@class Lib.Logview.View.Node : Lib.Tree.Node
---@field spans? { [1]: integer, [2]: integer, [3]: string }[]  byte ranges of `label` (0-based, end exclusive) and group

--- An item of a host's catalog of known messages, as far as the view reads it. A host may carry more in it.
---@class Lib.Logview.View.KnownItem
---@field title string  the short name shown at the entry (`known: <title>`)
---@field explain string  what the message means and what to do ("" when not written)
---@field severity string
---@field links string[]  where to read on

--- Which entries of a doc a host's catalog names.
---@class Lib.Logview.View.KnownMatch
---@field by_entry table<integer, integer[]>  position in `doc.entries` -> indices of the matching items
---@field hits table[]  per item with a hit, in catalog order (the host's own shape)
---@field count integer  entries with at least one hit

--- The timeline a host opened over a reading copy; a snapshot carries what `Host.timeline` makes of it.
---@class Lib.Logview.View.TimelineState
---@field range? Lib.Logview.Range  what it was built over (nil: the whole log)
---@field mode Lib.Logview.RangeMode  the clock it is on
---@field variant "table"|"mermaid"  how an export shows it

return {}
