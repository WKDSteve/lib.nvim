---@module 'lib.nvim.pick.core.topk'
--- The best `k` of many: a bounded heap with the worst kept entry on top, so an entry that does not make it
--- costs one comparison and one that does costs `log k`. The kept entries are put in order only when they are
--- read. A list shows a screenful; ordering every match of a large list on every key is what makes a picker
--- stall.
---
--- An entry is an index with a score and a tie-break key. Higher score first, then higher key, then lower
--- index: the order is total, so it does not depend on the order the entries came in.

local M = {}

---@class Lib.Pick.Core.TopKImpl: Lib.Pick.Core.TopK
---@field n integer
---@field idx integer[]
---@field score integer[]
---@field tie integer[]
---@field order integer[]|nil The entries best first, until the next change.
local TopK = {}
TopK.__index = TopK

---@param k integer
---@return Lib.Pick.Core.TopK
function M.new(k)
  if type(k) ~= "number" or k < 1 then
    error("lib.nvim.pick.core.topk: k must be a positive number", 2)
  end
  return setmetatable(
    { k = math.floor(k), n = 0, idx = {}, score = {}, tie = {}, order = nil },
    TopK
  )
end

---@param idx integer
---@param score integer
---@param tie integer
---@return boolean kept
function TopK:push(idx, score, tie)
  local ix, sc, ti = self.idx, self.score, self.tie
  local n = self.n
  if n < self.k then
    -- room left: sift up (a parent must be worse than its children)
    n = n + 1
    self.n = n
    local i = n
    while i > 1 do
      local p = math.floor(i / 2)
      local ps, pt, pi = sc[p], ti[p], ix[p]
      -- stop when the parent is worse than the new entry
      if ps < score or (ps == score and (pt < tie or (pt == tie and pi > idx))) then
        break
      end
      ix[i], sc[i], ti[i] = pi, ps, pt
      i = p
    end
    ix[i], sc[i], ti[i] = idx, score, tie
    self.order = nil
    return true
  end

  -- full: only an entry better than the worst kept one gets in
  local ws, wt, wi = sc[1], ti[1], ix[1]
  if not (score > ws or (score == ws and (tie > wt or (tie == wt and idx < wi)))) then
    return false
  end
  local i = 1
  while true do
    local c = i * 2
    if c > n then
      break
    end
    -- the worse of the two children
    local r = c + 1
    if r <= n then
      local cs, ct, ci = sc[c], ti[c], ix[c]
      local rs, rt, ri = sc[r], ti[r], ix[r]
      if rs < cs or (rs == cs and (rt < ct or (rt == ct and ri > ci))) then
        c = r
      end
    end
    local cs, ct, ci = sc[c], ti[c], ix[c]
    -- stop when the new entry is worse than that child
    if score < cs or (score == cs and (tie < ct or (tie == ct and idx > ci))) then
      break
    end
    ix[i], sc[i], ti[i] = ci, cs, ct
    i = c
  end
  ix[i], sc[i], ti[i] = idx, score, tie
  self.order = nil
  return true
end

---@return integer[] idx The kept indices, best first. Owned by the heap: read it, do not change it.
function TopK:sorted()
  local order = self.order
  if order then
    return order
  end
  local n = self.n
  local ix, sc, ti = self.idx, self.score, self.tie
  local slots = {}
  for i = 1, n do
    slots[i] = i
  end
  table.sort(slots, function(a, b)
    local sa, sb = sc[a], sc[b]
    if sa ~= sb then
      return sa > sb
    end
    local ta, tb = ti[a], ti[b]
    if ta ~= tb then
      return ta > tb
    end
    return ix[a] < ix[b]
  end)
  order = {}
  for i = 1, n do
    order[i] = ix[slots[i]]
  end
  self.order = order
  return order
end

---@return integer
function TopK:count()
  return self.n
end

function TopK:clear()
  self.n = 0
  self.order = nil
end

return M
