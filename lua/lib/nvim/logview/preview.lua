---@module 'lib.nvim.logview.preview'
--- The first rows of a reading copy as plain lines, without a buffer: the
--- preview of a file picker. Every entry folded, rendered
--- by the same `render.row` as the view itself.

require("lib.nvim.logview.@types")

local nodes = require("lib.nvim.logview.nodes")
local render = require("lib.nvim.logview.render")

local M = {}

--- The header row: file, format and how much it condensed.
---@param doc Lib.Logview.Doc
---@return string
function M.title(doc)
  local name = doc.path:match("[^/\\]+$") or doc.path
  local fmt = doc.known and ("%s (%.2f)"):format(doc.format.label, doc.confidence or 0)
    or "unknown format: shown line by line"
  return ("%s · %s · %d lines → %d entries"):format(name, fmt, doc.lines, #doc.entries)
end

--- Nothing is unfolded in a preview: the loaders of the bodies never run.
---@type Lib.Logview.View.NodeCtx
local CTX = {
  mode = function()
    return "labelled"
  end,
  on_pagesource = function() end,
}

--- The title and the first entries, one line each.
---@param doc Lib.Logview.Doc
---@param max integer  lines in all
---@return string[]
function M.lines(doc, max)
  local out = { M.title(doc) }
  local width = #tostring(math.max(doc.lines, 1))
  for i, e in ipairs(doc.entries) do
    if #out >= max then
      break
    end
    local node = nodes.entry(i, e, CTX)
    -- A folded row as `lib.nvim.tree` would report it (one leaf, no status, nothing loading).
    local row = {
      agg = { counts = {}, total = 1 },
      id = node.id,
      node = node,
      depth = 1,
      expandable = node.expandable == true,
      expanded = false,
      loading = false,
    } --[[@as Lib.Tree.Row]]
    out[#out + 1] = (render.row(row, width))
  end
  return out
end

return M
