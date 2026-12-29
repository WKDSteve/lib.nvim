---@module 'lib.nvim.tree'
--- Pure tree core: node model, fold state, flatten to visible rows, aggregation over children, id <-> row
--- mapping and incremental invalidation. No `vim.api` call anywhere in this module: a window, a buffer or a
--- renderer is the consumer's business (a sidebar, a test explorer, a picker).
---
--- A node is a table `{ id, label, kind?, status?, icon?, columns?, children? }`. `children` is a list of nodes,
--- or a function `children(node, cb)` that answers `cb(list)` / `cb(nil, err)` (lazy: read when first expanded,
--- sync or async). A node without `children` is a leaf. A node that says `expandable = true` can be opened
--- whatever it holds: an empty folder is still a folder.
---
--- Everything that changes the visible rows answers a list of **splices** `{ from, old_count, new_count }` (1-based
--- row numbers, applied in order to the consumer's own line array): replace `old_count` rows from `from` by
--- `new_count` rows read back with `tree:row(i)`. Nothing is re-flattened outside the touched subtree.
---
---```lua
--- local tree = require("lib.nvim.tree")
--- local t = tree.new({ root = { id = "/", label = "repo", children = { ... } }, hide_root = true })
--- for i = 1, t:count() do draw(t:row(i)) end
--- local changes = t:toggle("/src")          -- splices to apply to the drawn lines
--- changes = t:push({ id = "/src/a.lua", status = "failed" })   -- row + the aggregated parents
---```
---
--- Aggregation: the default rule gives every branch `{ status = worst status of its descendants, counts =
--- per-status counts of its leaves, total = number of leaves }`; `opts.severity` orders the statuses worst-first.
--- `opts.aggregate(node, child_aggs, default)` replaces it. After a change only the path to the root is
--- recomputed, and it stops at the first ancestor whose aggregate did not change.
---
--- See @types/init.lua for Lib.Tree.*.

require("lib.nvim.tree.@types")

local M = {}

local Tree = {}
Tree.__index = Tree

---@param a table|nil
---@param b table|nil
---@return boolean
local function agg_equal(a, b)
  if a == b then
    return true
  end
  if not a or not b or a.status ~= b.status or a.total ~= b.total then
    return false
  end
  for k, v in pairs(a.counts) do
    if b.counts[k] ~= v then
      return false
    end
  end
  for k in pairs(b.counts) do
    if a.counts[k] == nil then
      return false
    end
  end
  return true
end

---@param self Lib.Tree
---@param status string|nil
---@return integer rank higher = worse; unknown statuses rank below every listed one
local function rank_of(self, status)
  return self._rank[status] or 0
end

---@param self Lib.Tree
---@param node Lib.Tree.Node
---@param child_aggs Lib.Tree.Agg[]
---@return Lib.Tree.Agg
local function default_aggregate(self, node, child_aggs)
  if #child_aggs == 0 then
    local st = node.status
    return { status = st, counts = st and { [st] = 1 } or {}, total = 1 }
  end
  local counts, total, worst, worst_rank = {}, 0, nil, -1
  for _, a in ipairs(child_aggs) do
    total = total + a.total
    for st, n in pairs(a.counts) do
      counts[st] = (counts[st] or 0) + n
    end
    if a.status ~= nil then
      local r = rank_of(self, a.status)
      if r > worst_rank then
        worst, worst_rank = a.status, r
      end
    end
  end
  return { status = worst, counts = counts, total = total }
end

---@param self Lib.Tree
---@param e Lib.Tree.Entry
local function compute_agg(self, e)
  local aggs = {}
  -- how many children carry each aggregate status: lets `shift_agg` find the worst one without a rescan
  local kid_status = {}
  if e.kids then
    for _, kid in ipairs(e.kids) do
      local a = self._by_id[kid].agg
      aggs[#aggs + 1] = a
      if a.status ~= nil then
        kid_status[a.status] = (kid_status[a.status] or 0) + 1
      end
    end
  end
  e.kid_status = kid_status
  local default = default_aggregate(self, e.node, aggs)
  if self._aggregate then
    local ok, custom = pcall(self._aggregate, e.node, aggs, default)
    if ok and type(custom) == "table" then
      custom.counts = custom.counts or {}
      custom.total = custom.total or default.total
      e.agg = custom
      return
    end
  end
  e.agg = default
end

---@param self Lib.Tree
---@param node Lib.Tree.Node
---@param parent_id string|nil
---@param depth integer
---@return Lib.Tree.Entry
local function register(self, node, parent_id, depth)
  assert(type(node) == "table" and node.id ~= nil, "tree: a node needs an id")
  local id = node.id
  assert(self._by_id[id] == nil, "tree: duplicate node id " .. tostring(id))
  local e = { id = id, node = node, parent = parent_id, depth = depth, state = "leaf" }
  self._by_id[id] = e
  self._size = self._size + 1
  local src = node.children
  if type(src) == "table" then
    e.state = "loaded"
    e.kids = {}
    for _, child in ipairs(src) do
      e.kids[#e.kids + 1] = register(self, child, id, depth + 1).id
    end
  elseif type(src) == "function" then
    e.state = "lazy"
  end
  compute_agg(self, e)
  return e
end

---@param self Lib.Tree
---@param id any
local function unregister(self, id)
  local e = self._by_id[id]
  if not e then
    return
  end
  if e.kids then
    for _, kid in ipairs(e.kids) do
      unregister(self, kid)
    end
  end
  self._by_id[id] = nil
  self._expanded[id] = nil
  self._size = self._size - 1
end

---@param self Lib.Tree
---@param e Lib.Tree.Entry
---@return boolean
local function expandable(self, e)
  return e.state == "lazy"
    or e.state == "loading"
    or e.state == "error"
    or (e.kids ~= nil and #e.kids > 0)
    -- The node says so itself. The core does not guess from `kind`: what a kind means is the reader's
    -- business, and an empty folder, an empty group and an empty test file want the same thing.
    or e.node.expandable == true
end

---@param self Lib.Tree
---@param e Lib.Tree.Entry
---@return Lib.Tree.Row
local function make_row(self, e)
  return {
    id = e.id,
    node = e.node,
    depth = e.depth - self._shift,
    expandable = expandable(self, e),
    expanded = self._expanded[e.id] == true,
    loading = e.state == "loading",
    error = e.err,
    agg = e.agg,
  }
end

---Append the rows of `e` and, when it is open and loaded, of its visible descendants.
---@param self Lib.Tree
---@param e Lib.Tree.Entry
---@param out Lib.Tree.Row[]
---@param skip_self boolean|nil
local function flatten_into(self, e, out, skip_self)
  if not skip_self then
    out[#out + 1] = make_row(self, e)
  end
  if (skip_self or self._expanded[e.id]) and e.kids then
    for _, kid in ipairs(e.kids) do
      flatten_into(self, self._by_id[kid], out)
    end
  end
end

---@param self Lib.Tree
---@param from integer
local function reindex(self, from)
  local rows, row_of = self._rows, self._row_of
  for i = from, #rows do
    row_of[rows[i].id] = i
  end
end

---Replace `old_n` rows from `from` by `new_rows`, keeping the id -> row map right.
---@param self Lib.Tree
---@param from integer
---@param old_n integer
---@param new_rows Lib.Tree.Row[]
local function splice(self, from, old_n, new_rows)
  local rows, row_of = self._rows, self._row_of
  local n, new_n = #rows, #new_rows
  for i = from, from + old_n - 1 do
    row_of[rows[i].id] = nil
  end
  if new_n > old_n then
    local shift = new_n - old_n
    for i = n, from + old_n, -1 do
      rows[i + shift] = rows[i]
    end
  elseif new_n < old_n then
    local shift = old_n - new_n
    for i = from + old_n, n do
      rows[i - shift] = rows[i]
    end
    for i = n - shift + 1, n do
      rows[i] = nil
    end
  end
  for i = 1, new_n do
    rows[from + i - 1] = new_rows[i]
  end
  if new_n ~= old_n then
    reindex(self, from)
  else
    for i = from, from + new_n - 1 do
      row_of[rows[i].id] = i
    end
  end
end

---How many rows the subtree of the row at `r` takes (the row itself included).
---@param self Lib.Tree
---@param r integer
---@return integer
local function span(self, r)
  local rows = self._rows
  local depth = rows[r].depth
  local i = r + 1
  while rows[i] and rows[i].depth > depth do
    i = i + 1
  end
  return i - r
end

---Re-flatten the subtree of `e` if it is visible; a splice, or nil when it is not shown.
---@param self Lib.Tree
---@param e Lib.Tree.Entry
---@param changes Lib.Tree.Splice[]
local function refresh_subtree(self, e, changes)
  if self._hide_root and e.id == self._root then
    -- The root is not a row: its subtree is every row there is.
    local old_n = #self._rows
    local fresh = {}
    flatten_into(self, e, fresh, true)
    self._rows, self._row_of = fresh, {}
    reindex(self, 1)
    changes[#changes + 1] = { from = 1, old_count = old_n, new_count = #fresh }
    return
  end
  local r = self._row_of[e.id]
  if not r then
    return
  end
  local old_n = span(self, r)
  local fresh = {}
  flatten_into(self, e, fresh)
  splice(self, r, old_n, fresh)
  changes[#changes + 1] = { from = r, old_count = old_n, new_count = #fresh }
end

---Update the default aggregate of `e` for one child whose aggregate went from `old` to `new`, without visiting the
---other children: counts and total move by the difference, the status comes from `e.kid_status`. Rescanning every
---child on each push made N status pushes under one folder O(N²) (20 000 tests: minutes).
---Returns false where only a full `compute_agg` gives the right answer: a custom `aggregate`, no bookkeeping, or
---two different statuses tied for worst (the full scan picks the first child's, which is order dependent).
---@param self Lib.Tree
---@param e Lib.Tree.Entry
---@param old Lib.Tree.Agg
---@param new Lib.Tree.Agg
---@return boolean done
local function shift_agg(self, e, old, new)
  local ks = e.kid_status
  if self._aggregate or not ks or not e.kids or #e.kids == 0 or not e.agg then
    return false
  end
  if old.status ~= nil then
    local n = (ks[old.status] or 0) - 1
    ks[old.status] = n > 0 and n or nil
  end
  if new.status ~= nil then
    ks[new.status] = (ks[new.status] or 0) + 1
  end
  local worst, worst_rank, tied = nil, -1, false
  for st in pairs(ks) do
    local r = rank_of(self, st)
    if r > worst_rank then
      worst, worst_rank, tied = st, r, false
    elseif r == worst_rank then
      tied = true
    end
  end
  if tied then
    return false -- compute_agg rebuilds `kid_status` from scratch, so the half-updated table above does no harm
  end
  local counts = {}
  for st, n in pairs(e.agg.counts) do
    counts[st] = n
  end
  for st, n in pairs(old.counts) do
    local left = (counts[st] or 0) - n
    counts[st] = left > 0 and left or nil
  end
  for st, n in pairs(new.counts) do
    counts[st] = (counts[st] or 0) + n
  end
  e.agg = { status = worst, counts = counts, total = e.agg.total - old.total + new.total }
  return true
end

---Rebuild the aggregate of `e` and then of its ancestors, stopping at the first one that did not change.
---Visible rows of the changed ancestors come back as 1:1 splices.
---@param self Lib.Tree
---@param e Lib.Tree.Entry
---@param changes Lib.Tree.Splice[]
local function propagate(self, e, changes)
  local cur = e
  local kid_before, kid_after ---@type Lib.Tree.Agg|nil, Lib.Tree.Agg|nil
  while cur do
    local before = cur.agg
    if not (kid_before and shift_agg(self, cur, kid_before, kid_after)) then
      compute_agg(self, cur)
    end
    local r = self._row_of[cur.id]
    if r and cur ~= e then
      if not agg_equal(before, cur.agg) then
        self._rows[r] = make_row(self, cur)
        changes[#changes + 1] = { from = r, old_count = 1, new_count = 1 }
      end
    end
    if cur ~= e and agg_equal(before, cur.agg) then
      break
    end
    kid_before, kid_after = before, cur.agg
    cur = cur.parent and self._by_id[cur.parent] or nil
  end
end

---@type fun(self: Lib.Tree, e: Lib.Tree.Entry, changes: Lib.Tree.Splice[])
local start_load

---@param opts Lib.Tree.Opts
---@return Lib.Tree
function M.new(opts)
  assert(type(opts) == "table" and opts.root, "tree.new: opts.root is required")
  local self = setmetatable({
    _by_id = {},
    _size = 0,
    _expanded = {},
    _rows = {},
    _row_of = {},
    _aggregate = opts.aggregate,
    _on_change = opts.on_change,
    _hide_root = opts.hide_root == true,
    _shift = opts.hide_root == true and 1 or 0,
    _rank = {},
  }, Tree)
  local sev = opts.severity
    or { "error", "failed", "fail", "running", "pending", "warn", "skipped", "passed", "ok" }
  for i, st in ipairs(sev) do
    self._rank[st] = #sev - i + 1
  end
  local root = register(self, opts.root, nil, 0)
  self._root = root.id
  self._expanded[root.id] = true
  -- The root counts as open from the start, so nothing ever expands it: a lazy root is asked here.
  -- An answer that comes at once is in the rows below; a later one arrives through `on_change`.
  if root.state == "lazy" then
    start_load(self, root, {})
  end
  for id in pairs(opts.expanded or {}) do
    if self._by_id[id] then
      self._expanded[id] = true
    end
  end
  self:refresh()
  return self
end

---Flatten everything from scratch (the constructor and the bulk operations do this; single changes never do).
function Tree:refresh()
  local rows = {}
  flatten_into(self, self._by_id[self._root], rows, self._hide_root)
  self._rows, self._row_of = rows, {}
  reindex(self, 1)
end

---@return integer
function Tree:count()
  return #self._rows
end

---@param i integer
---@return Lib.Tree.Row|nil
function Tree:row(i)
  return self._rows[i]
end

---@return Lib.Tree.Row[] rows the live list; do not modify it
function Tree:rows()
  return self._rows
end

---@param id any
---@return integer|nil row nil when the node does not exist or is hidden by a closed ancestor
function Tree:row_of(id)
  return self._row_of[id]
end

---@param id any
---@return Lib.Tree.Node|nil
function Tree:node(id)
  local e = self._by_id[id]
  return e and e.node or nil
end

---@param id any
---@return Lib.Tree.Agg|nil
function Tree:agg(id)
  local e = self._by_id[id]
  return e and e.agg or nil
end

---@param id any
---@return any|nil
function Tree:parent(id)
  local e = self._by_id[id]
  return e and e.parent or nil
end

---@return integer nodes number of nodes in the model, visible or not
function Tree:size()
  return self._size
end

---@param id any
---@return boolean
function Tree:is_expanded(id)
  return self._expanded[id] == true
end

---@param self Lib.Tree
---@param e Lib.Tree.Entry
---@param list Lib.Tree.Node[]|nil  what `children` answered
---@param err any  why there is no answer
---@param changes Lib.Tree.Splice[]
---@param async boolean  true when called back later: report through `on_change`
local function finish_load(self, e, list, err, changes, async)
  -- `self._by_id[e.id] ~= e`: the node was removed, or its parent re-read and
  -- the id now names a fresh entry. A late answer belongs to neither.
  if e.state ~= "loading" or self._by_id[e.id] ~= e then
    return
  end
  if err ~= nil or type(list) ~= "table" then
    e.state, e.err = "error", tostring(err or "no children returned")
  else
    e.state, e.err, e.kids = "loaded", nil, {}
    for _, child in ipairs(list) do
      e.kids[#e.kids + 1] = register(self, child, e.id, e.depth + 1).id
    end
  end
  local own = {}
  propagate(self, e, own)
  refresh_subtree(self, e, own)
  for _, c in ipairs(own) do
    changes[#changes + 1] = c
  end
  if async and self._on_change and #own > 0 then
    pcall(self._on_change, own)
  end
end

---@param self Lib.Tree
---@param e Lib.Tree.Entry
---@param changes Lib.Tree.Splice[]
start_load = function(self, e, changes)
  e.state = "loading"
  local sync = true
  local called = false
  local ok, thrown = pcall(e.node.children, e.node, function(list, err)
    if called then
      return
    end
    called = true
    finish_load(self, e, list, err, changes, not sync)
  end)
  sync = false
  if not ok and not called then
    called = true
    finish_load(self, e, nil, thrown, changes, false)
  end
end

---Open `id`. A lazy node starts loading (the row shows `loading` until the answer arrives; async answers
---come through `opts.on_change`).
---@param id any
---@return Lib.Tree.Splice[]
function Tree:expand(id)
  local changes = {}
  local e = self._by_id[id]
  if not e or self._expanded[id] or not expandable(self, e) then
    return changes
  end
  self._expanded[id] = true
  if e.state == "lazy" or e.state == "error" then
    start_load(self, e, changes)
  end
  if #changes == 0 then
    -- still loading, or already loaded: redraw the node with its new open state
    refresh_subtree(self, e, changes)
  end
  return changes
end

---@param id any
---@return Lib.Tree.Splice[]
function Tree:collapse(id)
  local changes = {}
  local e = self._by_id[id]
  if not e or not self._expanded[id] or id == self._root and self._hide_root then
    return changes
  end
  self._expanded[id] = nil
  refresh_subtree(self, e, changes)
  return changes
end

---@param id any
---@return Lib.Tree.Splice[]
function Tree:toggle(id)
  if self._expanded[id] then
    return self:collapse(id)
  end
  return self:expand(id)
end

---Open every ancestor of `id` so that its row exists (a lazy one loads first, then the next level continues).
---@param id any
---@return Lib.Tree.Splice[]
function Tree:reveal(id)
  local changes = {}
  local chain = {}
  local e = self._by_id[id]
  while e and e.parent do
    e = self._by_id[e.parent]
    table.insert(chain, 1, e)
  end
  for _, anc in ipairs(chain) do
    for _, c in ipairs(self:expand(anc.id)) do
      changes[#changes + 1] = c
    end
  end
  return changes
end

---Close everything (the root stays open).
---@return Lib.Tree.Splice[]
function Tree:collapse_all()
  local old = #self._rows
  self._expanded = { [self._root] = true }
  self:refresh()
  return { { from = 1, old_count = old, new_count = #self._rows } }
end

---Open every loaded node above depth `n` and close the rest (`n = 1`: the root's children are shown).
---@param n integer
---@return Lib.Tree.Splice[]
function Tree:set_depth(n)
  local old = #self._rows
  self._expanded = { [self._root] = true }
  for id, e in pairs(self._by_id) do
    if e.depth < n and e.state == "loaded" and e.kids and #e.kids > 0 then
      self._expanded[id] = true
    end
  end
  self:refresh()
  return { { from = 1, old_count = old, new_count = #self._rows } }
end

---Replace the children of `id` (or turn a leaf into a branch).
---@param id any
---@param list Lib.Tree.Node[]
---@return Lib.Tree.Splice[]
function Tree:set_children(id, list)
  local changes = {}
  local e = self._by_id[id]
  if not e then
    return changes
  end
  if e.kids then
    for _, kid in ipairs(e.kids) do
      unregister(self, kid)
    end
  end
  e.kids, e.state, e.err = {}, "loaded", nil
  e.node.children = list
  for _, child in ipairs(list) do
    e.kids[#e.kids + 1] = register(self, child, id, e.depth + 1).id
  end
  propagate(self, e, changes)
  refresh_subtree(self, e, changes)
  return changes
end

---Bring the kids of `e` in line with `list` in the model, without touching a row. Answers the ids that
---were kids before (in their order) and, per id, whether a kept kid looks different now.
---@param self Lib.Tree
---@param e Lib.Tree.Entry
---@param list Lib.Tree.Node[]
---@param deep boolean
---@return any[] before
---@return table<any, true> touched  Kept kids whose node changed (a field, or with `deep` anything below).
local function merge_kids(self, e, list, deep)
  local before = e.kids or {}
  local old = {}
  for _, kid in ipairs(before) do
    old[kid] = true
  end
  local kids, touched = {}, {}
  for _, child in ipairs(list) do
    assert(type(child) == "table" and child.id ~= nil, "tree: a node needs an id")
    local cid = child.id
    local ce = old[cid] and self._by_id[cid] or nil
    if ce and (ce.state == "leaf") == (child.children == nil) then
      local node = ce.node
      if node == child then
        -- the very table the tree holds, handed in again: whoever did that may have changed it in
        -- place, and there is nothing left to compare it with
        touched[cid] = true
      else
        for k in pairs(node) do
          if k ~= "children" and child[k] == nil then
            node[k] = nil
            touched[cid] = true
          end
        end
        for k, v in pairs(child) do
          if k ~= "children" and node[k] ~= v then
            node[k] = v
            touched[cid] = true
          end
        end
      end
      if deep and child.children ~= nil then
        -- the subtree comes with the node: mix it in level by level, so what is open below stays open
        node.children = child.children
        if type(child.children) == "table" then
          if ce.state == "loaded" or ce.state == "leaf" then
            merge_kids(self, ce, child.children, true)
          else
            -- never read (lazy), still being read, or failed: the list is the answer
            ce.kids = {}
            for _, grand in ipairs(child.children) do
              ce.kids[#ce.kids + 1] = register(self, grand, cid, ce.depth + 1).id
            end
          end
          ce.state, ce.err = "loaded", nil
          touched[cid] = true
        end
      end
      if ce.state == "leaf" or (deep and ce.kids ~= nil) then
        compute_agg(self, ce)
      end
    else
      if ce then
        -- the same id, another kind of node (a leaf became a branch): its rows are not the old ones
        unregister(self, cid)
        touched[cid] = true
      end
      register(self, child, e.id, e.depth + 1)
    end
    old[cid] = nil
    kids[#kids + 1] = cid
  end
  for gone in pairs(old) do
    unregister(self, gone)
  end
  e.kids, e.state, e.err = kids, "loaded", nil
  return before, touched
end

---Bring the children of `id` in line with `list` and keep what stays: a child whose id is in `list` again
---keeps its entry, so its subtree and the fold state below it survive, and its node table takes the fields
---of the new one (fields the new node lacks are dropped; `children` is left alone). Children missing from
---`list` are removed, new ones are registered, the order is the one of `list`.
---
---This is the call for "the directory was read again": `set_children` would forget every open folder below.
---A child that changed between leaf and branch is replaced like a new one.
---
---Only the rows that changed are reported: the children from the first that is new, gone, moved or looks
---different to the last such one. One new file among ten thousand is one splice of one row, not the folder.
---
---With `opts.deep` the lists below come with it: a kept child that carries a `children` list has that list
---mixed in the same way, level by level (a whole tree that was built again: a git status, diagnostics), and a
---kept child that carries a loader keeps its children and takes the new loader. The rows of the node are then
---reported as one block.
---@param id any
---@param list Lib.Tree.Node[]
---@param opts? { deep?: boolean }
---@return Lib.Tree.Splice[]
function Tree:merge_children(id, list, opts)
  local changes = {}
  local e = self._by_id[id]
  if not e then
    return changes
  end
  local deep = opts ~= nil and opts.deep == true
  local was_expandable = expandable(self, e)
  local before, touched = merge_kids(self, e, list, deep)
  propagate(self, e, changes)

  local own_row = self._row_of[id]
  local shown = self._expanded[id] == true
    and (own_row ~= nil or (self._hide_root and id == self._root))
  if deep or not shown then
    refresh_subtree(self, e, changes)
    return changes
  end

  -- the node's own row: it may have gained or lost its expander
  if own_row and was_expandable ~= expandable(self, e) then
    self._rows[own_row] = make_row(self, e)
    changes[#changes + 1] = { from = own_row, old_count = 1, new_count = 1 }
  end

  local after = e.kids
  local n_old, n_new = #before, #after
  local head, limit = 0, math.min(n_old, n_new)
  while head < limit and before[head + 1] == after[head + 1] and not touched[after[head + 1]] do
    head = head + 1
  end
  local tail = 0
  limit = limit - head
  while
    tail < limit
    and before[n_old - tail] == after[n_new - tail]
    and not touched[after[n_new - tail]]
  do
    tail = tail + 1
  end
  if head == n_old and head == n_new then
    return changes
  end

  -- the rows of the kids that were there: read before any of them is replaced (the rows still say what
  -- was on screen; a kid that is gone from the model has its rows until the splice below)
  local row_of = self._row_of
  local from, old_n
  if head < n_old - tail then
    from = row_of[before[head + 1]]
    local last_row = row_of[before[n_old - tail]]
    old_n = last_row + span(self, last_row) - from
  else
    -- nothing of the old kids is replaced: the new ones go in before the first kid of the tail, or
    -- behind the last kid there is, or right below the node when it had none
    old_n = 0
    local next_kid = before[head + 1]
    if next_kid ~= nil then
      from = row_of[next_kid]
    elseif n_old > 0 then
      local last_row = row_of[before[n_old]]
      from = last_row + span(self, last_row)
    else
      from = (own_row or 0) + 1
    end
  end
  local fresh = {}
  for i = head + 1, n_new - tail do
    flatten_into(self, self._by_id[after[i]], fresh)
  end
  if old_n > 0 or #fresh > 0 then
    splice(self, from, old_n, fresh)
    changes[#changes + 1] = { from = from, old_count = old_n, new_count = #fresh }
  end
  return changes
end

---Ask the loader of a node again and mix the answer into what is there (`merge_children`): open folders
---below stay open. For a node whose `children` is a function and that was read before; a node that was never
---read has nothing to bring up to date (it is read when it is opened). An answer that comes at once is in the
---splices returned, a later one arrives through `opts.on_change`. When the loader fails, what is shown stays.
---@param id any
---@param opts? { deep?: boolean }  Handed to `merge_children`.
---@return Lib.Tree.Splice[]
function Tree:reload(id, opts)
  local changes = {}
  local e = self._by_id[id]
  if not e or type(e.node.children) ~= "function" then
    return changes
  end
  if e.state == "lazy" or e.state == "loading" then
    return changes
  end
  if e.state == "error" then
    -- the last answer was a failure: ask as an open does
    start_load(self, e, changes)
    return changes
  end
  -- only the newest answer counts: a second reload overtakes the first
  e.asked = (e.asked or 0) + 1
  local asked = e.asked
  local sync, called = true, false
  pcall(e.node.children, e.node, function(list)
    if called then
      return
    end
    called = true
    if self._by_id[id] ~= e or e.asked ~= asked or type(list) ~= "table" then
      return
    end
    local own = self:merge_children(id, list, opts)
    if sync then
      for _, c in ipairs(own) do
        changes[#changes + 1] = c
      end
    elseif self._on_change and #own > 0 then
      pcall(self._on_change, own)
    end
  end)
  sync = false
  return changes
end

---Remove a node (and its subtree) from the model.
---@param id any
---@return Lib.Tree.Splice[]
function Tree:remove(id)
  local changes = {}
  local e = self._by_id[id]
  if not e or not e.parent then
    return changes
  end
  local parent = self._by_id[e.parent]
  for i, kid in ipairs(parent.kids) do
    if kid == id then
      table.remove(parent.kids, i)
      break
    end
  end
  local r = self._row_of[id]
  if r then
    local n = span(self, r)
    splice(self, r, n, {})
    changes[#changes + 1] = { from = r, old_count = n, new_count = 0 }
  end
  unregister(self, id)
  local rest = {}
  propagate(self, parent, rest)
  -- the parent's own row (state of `expandable`) may have changed too
  local pr = self._row_of[parent.id]
  if pr then
    self._rows[pr] = make_row(self, parent)
    rest[#rest + 1] = { from = pr, old_count = 1, new_count = 1 }
  end
  for _, c in ipairs(rest) do
    changes[#changes + 1] = c
  end
  return changes
end

---Merge an update into a node: `{ id = ..., label?, status?, icon?, columns?, kind?, children? }`. Only fields
---present are changed; `clear = { "columns", ... }` names fields to take away (a field that is `nil` in the
---update cannot say that). A `children` list replaces the subtree; a status change rebuilds the aggregates up
---the path to the root and reports only the rows that really changed.
---@param update Lib.Tree.Update
---@return Lib.Tree.Splice[]
function Tree:push(update)
  local changes = {}
  local e = update and self._by_id[update.id]
  if not e then
    return changes
  end
  for k, v in pairs(update) do
    if k ~= "id" and k ~= "children" and k ~= "clear" then
      e.node[k] = v
    end
  end
  if type(update.clear) == "table" then
    for _, k in ipairs(update.clear) do
      if k ~= "id" and k ~= "children" then
        e.node[k] = nil
      end
    end
  end
  if update.children ~= nil then
    return self:set_children(update.id, update.children)
  end
  local r = self._row_of[e.id]
  if r then
    self._rows[r] = make_row(self, e)
    changes[#changes + 1] = { from = r, old_count = 1, new_count = 1 }
  end
  propagate(self, e, changes)
  return changes
end

---A node changed behind the tree's back (the consumer edited the table): re-read it, its aggregate and its
---ancestors. With `deep`, also re-flatten its subtree.
---@param id any
---@param deep boolean|nil
---@return Lib.Tree.Splice[]
function Tree:invalidate(id, deep)
  local changes = {}
  local e = self._by_id[id]
  if not e then
    return changes
  end
  if deep then
    return self:set_children(id, type(e.node.children) == "table" and e.node.children or {})
  end
  return self:push({ id = id })
end

return M
