---@module 'lib.nvim.logview'
--- The reading copy of a log as a view: a scratch buffer with one row per entry over `lib.nvim.tree`, bodies
--- unfolded on demand, jumps, a filter stack, a time range and marks. The pure core (formats, entries,
--- merge, range, timeline, export) is `lib.lua.logview`.
---
---   local view = require("lib.nvim.logview").create({ name = "myplugin", filetype = "mylog" })
---   local doc = require("lib.lua.logview.doc").build(text, path)
---   local buf, win = view.open(doc)
---
--- Nothing loads this module but its caller: the view and its helpers come in with the first `create`.

local M = {}

--- A view of reading copies for one plugin: its own buffers, keys and marks (`lib.nvim.logview.view`).
---@param host? Lib.Logview.View.Host  what the plugin brings; every field has a default
---@return table view
function M.create(host)
  return require("lib.nvim.logview.view").create(host)
end

return M
