---@module 'lib.nvim.pick.core.matcher'
--- A parsed query applied to one item: does it match, how well, and (only when a row is drawn) where.
---
--- The rank of a match is its score and, between equal scores, a tie-break key; both as fzf v0.73.1 computes
--- them (`src/pattern.go` `extendedMatch`, `src/result.go` `buildResult`; https://github.com/junegunn/fzf, MIT
--- License, Copyright (c) 2013-2026 Junegunn Choi): the scores of the sets add up, the shorter text wins a tie,
--- and with the scheme `path` a match that starts closer behind the last path separator wins it first.

local algo = require("lib.nvim.pick.core.algo")
local fold = require("lib.nvim.pick.core.fold")

local M = {}

local byte = string.byte
local is_wide = fold.is_wide
local match_term = algo.match

local MAX16 = 65535

---@class Lib.Pick.Core.MatcherImpl: Lib.Pick.Core.Matcher
---@field sets Lib.Pick.Core.Term[][]
---@field nsets integer
---@field scheme Lib.Pick.Core.Scheme
---@field fields table<string, fun(item: any): string|nil>
---@field one Lib.Pick.Core.Term|nil The only term, if it is a plain one on the item's text (the common case).
local Matcher = {}
Matcher.__index = Matcher

---@type integer[]
local scratch = {}

---Length of `text` in characters without the blanks at its ends, at most 65535.
---@param text string
---@param wide boolean
---@return integer
local function trim_length(text, wide)
  local len = #text
  if wide then
    len = fold.codepoints(text, scratch)
    local from, to = 1, len
    while from <= to and fold.class_of[scratch[from]] == fold.WHITE do
      from = from + 1
    end
    while to >= from and fold.class_of[scratch[to]] == fold.WHITE do
      to = to - 1
    end
    len = to - from + 1
  elseif len > 0 then
    local from, to = 1, len
    local b = byte(text, from)
    while from <= to and (b == 32 or (b >= 9 and b <= 13)) do
      from = from + 1
      b = byte(text, from)
    end
    b = byte(text, to)
    while to >= from and (b == 32 or (b >= 9 and b <= 13)) do
      to = to - 1
      b = byte(text, to)
    end
    len = to - from + 1
  end
  return len < MAX16 and len or MAX16
end

---The tie-break key of a match: higher is better.
---@param text string
---@param wide boolean
---@param path boolean
---@param begin integer|nil First character of the match in the text, nil if no term matched a piece of it.
---@return integer
local function tie_of(text, wide, path, begin)
  local path_val = 0
  if path then
    path_val = MAX16
    if begin then
      -- As fzf does it, quirk included: the separator is looked for in bytes while `begin` counts characters
      -- (`buildResult` walks the Go string). In a path with characters beyond ASCII before its last separator
      -- a match in the file name therefore loses this tie-break. The fixture holds it.
      local delim = 0
      for i = #text, 1, -1 do
        local b = byte(text, i)
        if b == 47 or b == 92 then
          delim = i
          break
        end
      end
      if delim <= begin then
        path_val = begin - delim
        if path_val > MAX16 then
          path_val = MAX16
        end
      end
    end
  end
  return (MAX16 - path_val) * 65536 + (MAX16 - trim_length(text, wide))
end

---@param text string
---@param item? any
---@param wide? boolean Whether `text` holds a byte beyond ASCII, if the caller knows.
---@return integer|nil score, integer|nil tie
function Matcher:match(text, item, wide)
  if wide == nil then
    wide = is_wide(text)
  end
  local scheme = self.scheme
  local one = self.one
  if one then
    -- the pathname tie-break wants the real start of the match, which only the trace back knows (fzf does
    -- the same: `withPos` is on whenever that criterion is)
    local score, from = match_term(text, wide, one, scheme, scheme.path)
    if not score then
      return nil, nil
    end
    if score > MAX16 then
      score = MAX16
    elseif score < 0 then
      score = 0
    end
    return score, tie_of(text, wide, scheme.path, from)
  end

  local sets = self.sets
  local total = 0
  ---@type integer|nil
  local begin
  for si = 1, self.nsets do
    local set = sets[si]
    local matched, set_score = false, 0
    for ti = 1, #set do
      local term = set[ti]
      local score, from, to
      if term.field then
        local getter = self.fields[term.field]
        local value = getter and getter(item)
        if value ~= nil then
          value = tostring(value)
          score = match_term(value, is_wide(value), term, scheme, false)
        end
      else
        score, from, to = match_term(text, wide, term, scheme, scheme.path)
      end
      if score then
        if not term.inv then
          matched, set_score = true, score
          if from and from < to and (not begin or from < begin) then
            begin = from
          end
          break
        end
      elseif term.inv then
        -- an inverse term that holds satisfies the set; a later term of it may still add a score
        matched, set_score = true, 0
      end
    end
    if not matched then
      return nil, nil
    end
    total = total + set_score
  end
  if not self.query.sortable then
    -- only inverse terms: nothing ranks, the order of the input stays
    return 0, 0
  end
  if total > MAX16 then
    total = MAX16
  elseif total < 0 then
    total = 0
  end
  return total, tie_of(text, wide, scheme.path, begin)
end

---@param ranges integer[][]
---@return integer[][]
local function merge(ranges)
  table.sort(ranges, function(a, b)
    if a[1] ~= b[1] then
      return a[1] < b[1]
    end
    return a[2] < b[2]
  end)
  local out = {}
  for _, r in ipairs(ranges) do
    local last = out[#out]
    if last and r[1] <= last[2] then
      if r[2] > last[2] then
        last[2] = r[2]
      end
    else
      out[#out + 1] = { r[1], r[2] }
    end
  end
  return out
end

---Where the query matches: byte ranges per field, for the highlights of a drawn row. This is the expensive
---half of matching (the alignment is traced back), so it is asked per visible row, never per item.
---@param text string
---@param item? any
---@return table<string, integer[][]> ranges `{ from, to }`: 0-based bytes, end exclusive, sorted and merged.
function Matcher:positions(text, item)
  ---@type table<string, integer[][]>
  local out = {}
  local scheme = self.scheme
  for si = 1, self.nsets do
    local set = self.sets[si]
    for ti = 1, #set do
      local term = set[ti]
      if not term.inv then
        ---@type string|nil
        local value = text
        if term.field then
          local getter = self.fields[term.field]
          local got = getter and getter(item)
          value = got ~= nil and tostring(got) or nil
        end
        if value then
          local wide = is_wide(value)
          local score, from, to, npos = match_term(value, wide, term, scheme, true)
          if score then
            local name = term.field or "text"
            local ranges = out[name] or {}
            out[name] = ranges
            local offsets = algo.offsets
            if npos and npos > 0 then
              local pos = algo.pos
              for i = 1, npos do
                local c = pos[i]
                if wide then
                  ranges[#ranges + 1] = { offsets[c] - 1, offsets[c + 1] - 1 }
                else
                  ranges[#ranges + 1] = { c - 1, c }
                end
              end
            elseif from < to then
              if wide then
                ranges[#ranges + 1] = { offsets[from] - 1, offsets[to] - 1 }
              else
                ranges[#ranges + 1] = { from - 1, to - 1 }
              end
            end
            break -- the first term of a set that matches is the one that counted
          end
        end
      end
    end
  end
  for name, ranges in pairs(out) do
    out[name] = merge(ranges)
  end
  return out
end

---@param query Lib.Pick.Core.Query
---@param opts? Lib.Pick.Core.MatcherOpts
---@return Lib.Pick.Core.Matcher
function M.new(query, opts)
  opts = opts or {}
  local self = setmetatable({}, Matcher)
  self.query = query
  self.sets = query.sets
  self.nsets = #query.sets
  self.scheme = fold.scheme(opts.scheme)
  self.fields = opts.fields or {}
  local only = self.nsets == 1 and #query.sets[1] == 1 and query.sets[1][1] or nil
  if only and not only.inv and not only.field then
    self.one = only
  end
  return self
end

return M
