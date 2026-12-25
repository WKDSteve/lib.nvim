---@module 'lib.lua.logview.own_lines'
--- The original lines that belong to an entry.
---
--- `src..src_end` is the entry as long as a log has one writer. `docker compose
--- logs` interleaves its services: an entry then holds lines that are not next to
--- each other, and the range covers lines of other services. Such a format says so
--- with `stream`; its entries name their lines in the body (`srcs`).
---
--- Pure.

local M = {}

--- The format an entry was read with; in a merged view that of its log.
---@param doc Lib.Logview.Doc
---@param e Lib.Logview.Entry
---@return Lib.Logview.Format|nil
local function format_of(doc, e)
  local file = e.file and doc.files and doc.files[e.file]
  return file and file.format or doc.format
end

--- Add the lines of one entry (no folded run) to the set `own`.
---@param own table<integer, true>
---@param e Lib.Logview.Entry
local function add(own, e)
  own[e.src] = true
  for _, part in ipairs(e.body or {}) do
    if part.kind == "stack" and not part.value.one_line then
      for i = 1, #part.value.lines do
        own[M.stack_line(part, i)] = true
      end
    elseif part.kind == "lines" then
      for i = 1, #part.value do
        own[part.srcs and part.srcs[i] or (part.src + i - 1)] = true
      end
    end
  end
end

--- The original line of line `n` of a `stack` part.
---@param part Lib.Logview.Body
---@param n integer
---@return integer
function M.stack_line(part, n)
  local value = part.value
  if value.one_line then
    return part.src
  end
  return value.srcs and value.srcs[n] or (part.src + n - 1)
end

--- The original lines of `e` as ascending ranges `{ first, last }`: one range for
--- every log with a single writer. The entry of a folded run holds the lines of
--- all its members. Blank lines at the end of an interleaved entry are left out
--- (its body does not hold them).
---@param doc Lib.Logview.Doc
---@param e Lib.Logview.Entry
---@return integer[][] ranges
function M.ranges(doc, e)
  local format = format_of(doc, e)
  if e.src_end <= e.src or not (format and format.stream) then
    return { { e.src, e.src_end } }
  end
  local own = {} ---@type table<integer, true>
  if e.rep then
    local member = {}
    for _, src in ipairs(e.rep.members) do
      member[src], own[src] = true, true
    end
    for _, x in ipairs(doc.entries) do
      if member[x.src] and x.file == e.file then
        add(own, x)
      end
    end
  else
    add(own, e)
  end
  local out = {} ---@type integer[][]
  for l = e.src, e.src_end do
    local cur = out[#out]
    if own[l] then
      if cur and cur[2] == l - 1 then
        cur[2] = l
      else
        out[#out + 1] = { l, l }
      end
    end
  end
  return out
end

return M
