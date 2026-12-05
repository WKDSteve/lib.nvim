---@module 'lib.lua.logview.entries'
--- Lines -> entries: an entry is the line a format recognises as a start plus the
--- continuation lines up to the next start (a stack trace, a wrapped JSON body).
---
--- Pure (no `vim.api`): the format decides what a start is and what an entry means;
--- this module only cuts the text and keeps the original line numbers, so every
--- entry stays quotable as `file:line`.

local M = {}

--- Split a log's text into lines: CRLF and CR are folded to LF, a trailing empty
--- line (the file's last newline) is not a line of its own.
---@param text string
---@return string[]
function M.lines(text)
  text = text:gsub("\r\n?", "\n")
  local out = {}
  local pos, len = 1, #text
  while pos <= len do
    local nl = text:find("\n", pos, true)
    if not nl then
      out[#out + 1] = text:sub(pos)
      break
    end
    out[#out + 1] = text:sub(pos, nl - 1)
    pos = nl + 1
  end
  return out
end

--- Cut `lines` into raw entries.
---
--- Lines before the first start (a file header, a BOM-only line) become entries of
--- their own, one per line, so nothing of the file is dropped.
---@param lines string[]
---@param is_start fun(line: string): boolean
---@return Lib.Logview.RawEntry[]
function M.cut(lines, is_start)
  local out = {}
  local cur
  for i, line in ipairs(lines) do
    if is_start(line) then
      cur = { src = i, src_end = i, head = line, cont = {} }
      out[#out + 1] = cur
    elseif cur then
      cur.cont[#cur.cont + 1] = line
      cur.src_end = i
    elseif line ~= "" then
      out[#out + 1] = { src = i, src_end = i, head = line, cont = {}, orphan = true }
    end
  end
  return out
end

return M
