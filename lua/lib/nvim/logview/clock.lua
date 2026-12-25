---@module 'lib.nvim.logview.clock'
--- The time column of a reading copy and what it measures between entries.
---
--- Modes (`tz` switches): `original` -- the time as the log writes it, in its
--- own zone; `utc` -- `t_ms` on the UTC clock (a log that writes no zone stays
--- as written, the status line counts those entries); `relative` -- distance to
--- the first timed entry of the doc (`+00:14:02.118`).
---
--- Between two shown entries: a distance from `delta_ms` of the view's settings on (`+2,3 s`,
--- at the row's end) and a gap row from `gap_minutes` on
--- (`── 14 min without an entry ──`).
---
--- Pure: no `vim.api`.

require("lib.nvim.logview.@types")

local time = require("lib.lua.time.parse")

local M = {}

M.MODES = { "original", "utc", "relative" }

local MS_DAY = 24 * 60 * 60 * 1000

--- Whether `mode` is one of `MODES`.
---@param mode any
---@return boolean
function M.valid(mode)
  for _, m in ipairs(M.MODES) do
    if m == mode then
      return true
    end
  end
  return false
end

--- The mode after `mode`.
---@param mode string
---@return string
function M.next(mode)
  for i, m in ipairs(M.MODES) do
    if m == mode then
      return M.MODES[i % #M.MODES + 1]
    end
  end
  return M.MODES[1]
end

--- The first time of a doc, the zero of `relative`.
---@param entries Lib.Logview.Entry[]
---@return integer|nil
function M.base(entries)
  local base
  for _, e in ipairs(entries) do
    if e.t_ms and (not base or e.t_ms < base) then
      base = e.t_ms
    end
  end
  return base
end

--- `+00:14:02.118`, `+2d 03:00:00.000`; a negative distance with `-`.
---@param ms integer
---@return string
function M.relative(ms)
  local sign = ms < 0 and "-" or "+"
  local a = math.abs(ms)
  local days = math.floor(a / MS_DAY)
  local clock = time.format(a - days * MS_DAY, "time")
  if days > 0 then
    return ("%s%dd %s"):format(sign, days, clock)
  end
  return sign .. clock
end

--- The time an entry shows in `mode` ("" without one).
---@param e Lib.Logview.Entry
---@param mode string
---@param base integer|nil  `M.base` of the doc
---@return string
function M.text(e, mode, base)
  if mode == "utc" then
    if e.t_ms then
      return time.format(e.t_ms, "time")
    end
  elseif mode == "relative" then
    if e.t_ms and base then
      return M.relative(e.t_ms - base)
    end
  end
  return e.time or ""
end

--- The first and last time of a row: a folded run spans its members.
---@param e Lib.Logview.Entry
---@return integer|nil first
---@return integer|nil last
function M.span(e)
  if e.rep then
    return e.rep.t_first or e.t_ms, e.rep.t_last or e.t_ms
  end
  return e.t_ms, e.t_ms
end

--- `14 min`, `2 h 5 min`: a gap's length without the sign.
---@param ms integer
---@return string
function M.gap_text(ms)
  return (time.delta(ms):gsub("^[+-]", ""))
end

---@class Lib.Logview.View.Step
---@field delta? string  distance to the shown entry before (`+2,3 s`), when over `delta_ms`
---@field gap? integer   milliseconds without an entry before this one, when over the gap threshold

--- What stands between consecutive shown entries, per entry (by list index).
---@param entries Lib.Logview.Entry[]  the entries shown, in order
---@param delta_ms integer  smallest distance shown (0: every one; negative: none)
---@param gap_ms integer  smallest gap shown as its own row (0 or less: none)
---@return table<integer, Lib.Logview.View.Step>
function M.steps(entries, delta_ms, gap_ms)
  local out = {}
  local prev
  for i, e in ipairs(entries) do
    local first, last = M.span(e)
    if first and prev then
      local d = first - prev
      if gap_ms > 0 and d >= gap_ms then
        out[i] = { gap = d }
      elseif delta_ms >= 0 and math.abs(d) >= delta_ms and d ~= 0 then
        out[i] = { delta = time.delta(d) }
      end
    end
    if last then
      prev = last
    end
  end
  return out
end

return M
