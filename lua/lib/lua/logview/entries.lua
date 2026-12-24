---@module 'lib.lua.logview.entries'
--- Lines -> entries: an entry is the line a format recognises as a start plus the
--- continuation lines up to the next start (a stack trace, a wrapped JSON body).
---
--- Pure (no `vim.api`): the format decides what a start is and what an entry means;
--- this module only cuts the text and keeps the original line numbers, so every
--- entry stays quotable as `file:line`.

local M = {}

--- `line` without the CRs at its end (CRLF, also a doubled CR); linear.
---@param line string
---@return string
local function without_cr(line)
  local n = #line
  while n > 0 and line:byte(n) == 13 do
    n = n - 1
  end
  return n == #line and line or line:sub(1, n)
end

--- Split a log's text into lines: LF and CRLF end a line, a trailing empty line
--- (the file's last newline) is not a line of its own. A CR inside a line (a
--- progress bar) stays in it, so the line numbers are those of the file; only a
--- text without any LF is split at CR.
---@param text string
---@return string[]
function M.lines(text)
  if not text:find("\n", 1, true) then
    text = text:gsub("\r", "\n")
  end
  local out = {}
  local pos, len = 1, #text
  while pos <= len do
    local nl = text:find("\n", pos, true)
    if not nl then
      out[#out + 1] = without_cr(text:sub(pos))
      break
    end
    out[#out + 1] = without_cr(text:sub(pos, nl - 1))
    pos = nl + 1
  end
  return out
end

--- Cut `lines` into raw entries.
---
--- Lines before the first start (a file header, a BOM-only line) become entries of
--- their own, one per line, so nothing of the file is dropped.
--- With `stream_of` (interleaved writers, `docker compose logs`) a continuation
--- line belongs to the last entry of its own stream, not to the last entry. The
--- entry then holds lines that are not next to each other: `cont_src` has the
--- original line of every continuation line, `src_end` the last of them. A
--- stream whose first line is no start gets an entry of its own.
---@param lines string[]
---@param is_start fun(line: string): boolean
---@param stream_of? fun(line: string): string|nil  who wrote the line; nil: as the line before
---@return Lib.Logview.RawEntry[]
function M.cut(lines, is_start, stream_of)
  local out = {}
  local cur
  local open = {} ---@type table<string, Lib.Logview.RawEntry>  the last entry of each stream
  for i, line in ipairs(lines) do
    local stream = stream_of and stream_of(line) or nil
    if is_start(line) or (stream and not open[stream]) then
      cur = { src = i, src_end = i, head = line, cont = {}, cont_src = stream_of and {} or nil }
      out[#out + 1] = cur
      if stream then
        open[stream] = cur
      end
    elseif cur then
      cur = stream and open[stream] or cur
      local n = #cur.cont + 1
      cur.cont[n] = line
      if cur.cont_src then
        cur.cont_src[n] = i
      end
      cur.src_end = i
    elseif line ~= "" then
      out[#out + 1] = { src = i, src_end = i, head = line, cont = {}, orphan = true }
    end
  end
  return out
end

return M
