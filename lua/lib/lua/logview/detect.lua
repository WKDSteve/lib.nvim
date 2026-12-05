---@module 'lib.lua.logview.detect'
--- Which format a log file is: every format of the register scores the file's
--- first lines (and its name) with a confidence from 0 to 1; the highest at or
--- above `THRESHOLD` wins, ties go to the format listed first.
---
--- Pure: the formats are passed in (`lib.lua.logview.registry`), a format
--- whose `detect` raises or answers nonsense scores 0 instead of taking the file
--- down.

local M = {}

--- Lines looked at to recognise a format.
M.HEAD_LINES = 20

--- Below this confidence a format does not claim a file.
M.THRESHOLD = 0.5

---@class Lib.Logview.Score
---@field format Lib.Logview.Format
---@field confidence number  0..1

--- The first `HEAD_LINES` lines.
---@param lines string[]
---@return string[]
function M.head(lines)
  local head = {}
  for i = 1, math.min(#lines, M.HEAD_LINES) do
    head[i] = lines[i]
  end
  return head
end

--- One format's confidence, clamped to 0..1; 0 when `detect` raises or does not
--- answer a number.
---@param format Lib.Logview.Format
---@param head string[]
---@param filename string
---@return number
function M.score(format, head, filename)
  local ok, score = pcall(format.detect, head, filename)
  if not ok or type(score) ~= "number" or score ~= score then
    return 0
  end
  return math.max(0, math.min(1, score))
end

--- Every format with a confidence above 0, the highest first (stable: equal
--- scores keep the register's order).
---@param lines string[]  the file's lines (only the head is looked at)
---@param filename string
---@param formats Lib.Logview.Format[]
---@return Lib.Logview.Score[]
function M.scores(lines, filename, formats)
  local head = M.head(lines)
  local out, order = {}, {}
  for i, f in ipairs(formats) do
    local c = M.score(f, head, filename)
    if c > 0 then
      local s = { format = f, confidence = c }
      out[#out + 1] = s
      order[s] = i
    end
  end
  table.sort(out, function(a, b)
    if a.confidence ~= b.confidence then
      return a.confidence > b.confidence
    end
    return order[a] < order[b]
  end)
  return out
end

--- The format that claims the file, or nil when none reaches `THRESHOLD`.
---@param lines string[]
---@param filename string
---@param formats Lib.Logview.Format[]
---@return Lib.Logview.Format|nil format
---@return number confidence  of the winner; else the best score seen (0 without any)
function M.best(lines, filename, formats)
  local scores = M.scores(lines, filename, formats)
  local top = scores[1]
  if top and top.confidence >= M.THRESHOLD then
    return top.format, top.confidence
  end
  return nil, top and top.confidence or 0
end

return M
