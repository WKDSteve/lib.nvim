---@module 'lib.nvim.logview.nodes'
--- Entries and their bodies as `lib.nvim.tree` nodes.
---
--- Bodies are lazy: a node's `children` is a loader the tree calls on the first
--- unfold, so a 500 kB log is cut and summarised up front, but its JSON and page
--- sources are decoded only when someone looks.
---
--- Every node carries `data = { src = <original line>, ... }` for the jump to the
--- original, and `spans` (byte ranges of its label, see `render`) for highlighting.

require("lib.nvim.logview.@types")

local pagesource = require("lib.lua.logview.pagesource")

local M = {}

--- Longest string value shown in full on a JSON row; longer ones say how much is cut.
M.MAX_VALUE = 300

---@class Lib.Logview.View.NodeCtx
---@field mode fun(): string  the page source mode of the view
---@field on_pagesource fun(id: any)  told about every page source node built (re-render on mode change)
---@field own? fun(): string[]  method prefixes of the program's own stack frames

--- Children of a page source part, in the view's current mode.
---@param id string
---@param xml string
---@param src integer
---@param mode string
---@return Lib.Tree.Node[]
function M.pagesource_children(id, xml, src, mode)
  local root, err = pagesource.parse(xml)
  if not root then
    return {
      {
        id = id .. "/err",
        label = "invalid XML: " .. tostring(err),
        data = { src = src },
        hl = "LogviewNote",
      },
    }
  end
  local rows, stats = pagesource.condense(root, mode)
  local out = {
    {
      id = id .. "/info",
      label = ("%d nodes, %d with text/id/description · showing %d (%s; gs switches)"):format(
        stats.nodes,
        stats.labelled,
        stats.shown,
        mode
      ),
      data = { src = src },
      hl = "LogviewInfo",
    },
  }
  for i, r in ipairs(rows) do
    local pad = string.rep("  ", r.depth)
    local spans = {}
    for _, s in ipairs(r.spans) do
      spans[#spans + 1] = { s[1] + #pad, s[2] + #pad, s[3] }
    end
    out[#out + 1] =
      { id = id .. "/" .. i, label = pad .. r.label, spans = spans, data = { src = src } }
  end
  return out
end

---@param value any
---@return boolean
local function is_page_source(value)
  return type(value) == "string"
    and (value:find("^%s*<%?xml") ~= nil or value:find("^%s*<hierarchy") ~= nil)
end

--- One JSON value as a node: scalars are leaves, tables load their members lazily.
---@param id string
---@param key string
---@param value any
---@param src integer
---@param ctx Lib.Logview.View.NodeCtx
---@return Lib.Tree.Node
local function json_node(id, key, value, src, ctx)
  local prefix = key .. ": "
  local key_span = { 0, #key, "LogviewKey" }
  if type(value) == "table" then
    local is_list = vim.islist(value)
    local n = is_list and #value or vim.tbl_count(value)
    local label = prefix .. (is_list and ("[%d]"):format(n) or ("{%d}"):format(n))
    return {
      id = id,
      label = label,
      spans = { key_span },
      data = { src = src },
      expandable = n > 0,
      children = n > 0 and function(_, cb)
        cb(M.json_children(id, value, src, ctx))
      end or nil,
    }
  end
  if is_page_source(value) then
    ctx.on_pagesource(id)
    return {
      id = id,
      label = prefix .. "page source",
      spans = { key_span },
      data = { src = src, pagesource = value },
      expandable = true,
      children = function(_, cb)
        cb(M.pagesource_children(id, value, src, ctx.mode()))
      end,
    }
  end
  if type(value) == "string" and value:find("\n", 1, true) then
    local lines = vim.split((value:gsub("\r", "")), "\n", { plain = true })
    return {
      id = id,
      label = ("%s(%d lines)"):format(prefix, #lines),
      spans = { key_span },
      data = { src = src },
      expandable = true,
      children = function(_, cb)
        local kids = {}
        for i, l in ipairs(lines) do
          kids[i] = { id = id .. "/" .. i, label = l, data = { src = src } }
        end
        cb(kids)
      end,
    }
  end
  local shown
  if value == vim.NIL or value == nil then
    shown = "null"
  elseif type(value) == "string" then
    shown = '"' .. value .. '"'
    if #value > M.MAX_VALUE then
      shown = ('"%s…" (+%d chars)'):format(value:sub(1, M.MAX_VALUE), #value - M.MAX_VALUE)
    end
  else
    shown = tostring(value)
  end
  return {
    id = id,
    label = prefix .. shown,
    spans = { key_span, { #prefix, #prefix + #shown, "LogviewValue" } },
    data = { src = src },
  }
end

--- The members of a JSON table: object keys sorted, list items in order.
---@param id string
---@param value table
---@param src integer
---@param ctx Lib.Logview.View.NodeCtx
---@return Lib.Tree.Node[]
function M.json_children(id, value, src, ctx)
  local out = {}
  if vim.islist(value) then
    for i, v in ipairs(value) do
      out[#out + 1] = json_node(id .. "/" .. i, ("[%d]"):format(i), v, src, ctx)
    end
    return out
  end
  local keys = vim.tbl_keys(value)
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)
  for _, k in ipairs(keys) do
    out[#out + 1] = json_node(id .. "/" .. tostring(k), tostring(k), value[k], src, ctx)
  end
  return out
end

local STACK_HL = {
  exception = "LogviewException",
  foreign = "LogviewInfo",
  marker = "LogviewInfo",
}

--- One node of a parsed stack trace as a tree node; exceptions and folded runs
--- of foreign frames load their rows on unfold.
---@param id string
---@param n Lib.Logview.StackNode
---@param part Lib.Logview.Body
---@return Lib.Tree.Node
local function stack_node(id, n, part)
  local src = require("lib.lua.logview.own_lines").stack_line(part, n.line)
  local hl = n.own and "LogviewOwn" or STACK_HL[n.kind]
  if n.kind == "frame" and not n.own then
    hl = "LogviewAttr"
  end
  local kids = n.children
  local node = { id = id, label = n.label, data = { src = src }, hl = hl }
  if kids and #kids > 0 then
    node.expandable = true
    node.children = function(_, cb)
      local out = {}
      for i, k in ipairs(kids) do
        out[i] = stack_node(id .. "/" .. i, k, part)
      end
      cb(out)
    end
  end
  return node
end

--- The rows of a stack part: the exception tree of `core.stack`. When the trace has
--- one exception and it is the entry's own message (line 1), its rows come up
--- directly instead of repeating the message as a row.
---@param id string
---@param part Lib.Logview.Body
---@param ctx Lib.Logview.View.NodeCtx
---@return Lib.Tree.Node[]
function M.stack_children(id, part, ctx)
  local roots = require("lib.lua.logview.stack").parse(part.value.lines, ctx.own and ctx.own())
  if #roots == 1 and roots[1].kind == "exception" and roots[1].line == 1 then
    roots = roots[1].children or {}
  end
  local out = {}
  for i, n in ipairs(roots) do
    out[i] = stack_node(id .. "/" .. i, n, part)
  end
  return out
end

--- The rows of a `tree` body (a report's grouped list, F12's folders); a row's
--- own rows load on unfold.
---@param id string
---@param items Lib.Logview.TreeItem[]
---@return Lib.Tree.Node[]
function M.tree_children(id, items)
  local out = {}
  for i, item in ipairs(items) do
    local nid = id .. "/" .. i
    local kids = item.children
    local node = { id = nid, label = item.label, data = { src = item.src }, hl = item.hl }
    if kids and #kids > 0 then
      node.expandable = true
      node.children = function(_, cb)
        cb(M.tree_children(nid, kids))
      end
    end
    out[i] = node
  end
  return out
end

--- The children a body part unfolds to.
---@param id string
---@param part Lib.Logview.Body
---@param ctx Lib.Logview.View.NodeCtx
---@return Lib.Tree.Node[]
function M.part_children(id, part, ctx)
  if part.kind == "stack" then
    return M.stack_children(id, part, ctx)
  end
  if part.kind == "pagesource" then
    ctx.on_pagesource(id)
    return M.pagesource_children(id, part.value, part.src, ctx.mode())
  end
  if part.kind == "json" then
    return M.json_children(id, part.value, part.src, ctx)
  end
  if part.kind == "tree" then
    return M.tree_children(id, part.value)
  end
  local out = {}
  for i, l in ipairs(part.value) do
    out[i] = {
      id = id .. "/" .. i,
      label = l,
      data = { src = part.srcs and part.srcs[i] or part.src },
    }
  end
  return out
end

--- An entry as a tree node. One body part unfolds directly; several (request and
--- response) become a node each.
---@param i integer  position in the doc
---@param e Lib.Logview.Entry
---@param ctx Lib.Logview.View.NodeCtx
---@param id? string  node id (default `e<i>`); a block's pass rows carry `e<i>/c<k>`
---@return Lib.Tree.Node
function M.entry(i, e, ctx, id)
  id = id or ("e" .. i)
  -- Rows inside a block are `member`s: drawn like an entry, but not one of the
  -- view's entry rows (those are addressed by `e<pos>` and counted).
  local kind = id == "e" .. i and "entry" or "member"
  local node = { id = id, label = e.text, kind = kind, data = { src = e.src, entry = e, pos = i } }
  local body = e.body
  if e.rep and e.rep.cycle then
    -- A block: a row saying what it stands for, then the elements of one pass.
    -- Taken out here: the closure below cannot see that `rep.cycle` is set.
    local rep = e.rep --[[@as Lib.Logview.Repeat]]
    local cycle = rep.cycle --[[@as { pos: integer, e: Lib.Logview.Entry }[] ]]
    local members = rep.members
    local label = ("%d passes of %d, %d entries, lines %d … %d (gr shows each)"):format(
      rep.passes or 0,
      #cycle,
      rep.n,
      members[1],
      members[#members]
    )
    node.expandable = true
    node.children = function(_, cb)
      local kids = {
        {
          id = id .. "/rep",
          label = label,
          data = { src = e.src },
          hl = "LogviewInfo",
        },
      }
      for k, el in ipairs(cycle) do
        kids[#kids + 1] = M.entry(el.pos, el.e, ctx, id .. "/c" .. k)
      end
      cb(kids)
    end
    return node
  end
  if e.rep then
    -- A folded run: a row saying which lines it stands for, then the first entry's body.
    local first = {}
    for k, v in pairs(e) do
      first[k] = v
    end
    first.rep = nil
    local plain = M.entry(i, first, ctx, id)
    local members = e.rep.members
    node.expandable = true
    node.children = function(_, cb)
      local info = {
        id = id .. "/rep",
        label = ("%d repeats, lines %d … %d (gr shows each)"):format(
          e.rep.n,
          members[1],
          members[#members]
        ),
        data = { src = e.src },
        hl = "LogviewInfo",
      }
      if not plain.children then
        cb({ info })
        return
      end
      ---@param kids Lib.Tree.Node[]
      plain.children(plain, function(kids)
        table.insert(kids, 1, info)
        cb(kids)
      end)
    end
    return node
  end
  if not body or #body == 0 then
    return node
  end
  node.expandable = true
  if #body == 1 then
    local part = body[1]
    if part.kind == "pagesource" then
      node.data.pagesource = part.value
    end
    node.children = function(_, cb)
      cb(M.part_children(id, part, ctx))
    end
    return node
  end
  node.children = function(_, cb)
    local kids = {}
    for j, part in ipairs(body) do
      local pid = id .. "/p" .. j
      kids[j] = {
        id = pid,
        label = part.label,
        data = { src = part.src, pagesource = part.kind == "pagesource" and part.value or nil },
        hl = "LogviewKey",
        expandable = true,
        children = function(_, cb2)
          cb2(M.part_children(pid, part, ctx))
        end,
      }
    end
    cb(kids)
  end
  return node
end

return M
