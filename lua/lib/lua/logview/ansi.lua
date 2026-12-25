---@module 'lib.lua.logview.ansi'
--- Terminal control sequences taken out of a stream of text, so that what a program wrote for a terminal
--- can be shown as plain lines.
---
--- Everything a terminal would act on goes, never shown and never carried out: colours and cursor moves
--- (CSI), window titles, clipboard writes and links (OSC), device control and private strings (DCS, APC,
--- PM, SOS), character set and keypad switches, and every other control character except tab and line
--- feed (a carriage return, a bell, a backspace).
---
--- A stream comes in blocks, and a block can end in the middle of a sequence: `stream()` keeps where it is
--- between two `feed`s. It keeps a state, never text: a sequence that is never closed swallows what follows
--- only up to the end of its line.
---
--- A carriage return goes like the other controls. A stream opened with `cr_ends_line` reads it as the end
--- of a line instead (a progress display that writes over itself becomes one line a step); a carriage
--- return with its line feed is one end, also where a block ends between the two.
---
--- Pure.

local M = {}

local ESC, BEL, LF, TAB, CR = 27, 7, 10, 9, 13

-- Where the reader is: in text, after an ESC, inside a CSI, inside a string (OSC, DCS, APC, PM, SOS), or
-- after an ESC inside a string (its end is `ESC \`).
local TEXT, ESCAPE, CSI, STRING, STRING_ESC = 1, 2, 3, 4, 5

-- A byte that is not plain text: every C0 control except tab and line feed, and DEL. Lua 5.1 and LuaJIT
-- write the zero byte of a pattern as `%z`, later versions as the byte itself.
local ZERO = ("\0"):find("%z") and "%z" or "\0"
local NEWLINE = string.char(LF)
local SPECIAL = "[" .. ZERO .. "\1-\8\11-\31\127]"

--- The opener of a string sequence after ESC: `]` (OSC), `P` (DCS), `_` (APC), `^` (PM), `X` (SOS).
---@param b integer
---@return boolean
local function opens_string(b)
  return b == 93 or b == 80 or b == 95 or b == 94 or b == 88
end

---@class Lib.Logview.AnsiStream
---@field state integer
---@field cr_ends_line boolean
---@field after_cr boolean  the last byte read was a carriage return that ended a line
local Stream = {}
Stream.__index = Stream

--- The text of the next block without its control sequences. A sequence the block ends in is finished by
--- a later block.
---@param chunk string
---@return string
function Stream:feed(chunk)
  local state = self.state
  local i, len = 1, #chunk
  if self.after_cr and len > 0 then
    -- The line feed of a carriage return the last block ended in: that end is already written.
    self.after_cr = false
    if chunk:byte(1) == LF then
      i = 2
    end
  end
  if state == TEXT and not chunk:find(SPECIAL, i) then
    return i == 1 and chunk or chunk:sub(i)
  end
  local cr_ends_line = self.cr_ends_line
  local out, n = {}, 0
  while i <= len do
    if state == TEXT then
      local at = chunk:find(SPECIAL, i)
      if not at then
        n = n + 1
        out[n] = chunk:sub(i)
        break
      end
      if at > i then
        n = n + 1
        out[n] = chunk:sub(i, at - 1)
      end
      local b = chunk:byte(at)
      i = at + 1
      if b == ESC then
        state = ESCAPE
      elseif b == CR and cr_ends_line then
        n = n + 1
        out[n] = NEWLINE
        if at == len then
          self.after_cr = true
        elseif chunk:byte(i) == LF then
          i = i + 1
        end
      end
    else
      local b = chunk:byte(i)
      if b == LF then
        -- No sequence holds a line feed: one that was never closed ends with its line.
        state = TEXT
        n = n + 1
        out[n] = NEWLINE
      elseif state == ESCAPE then
        if b == 91 then
          state = CSI
        elseif opens_string(b) then
          state = STRING
        elseif b >= 48 and b <= 126 then
          state = TEXT
        elseif b == TAB then
          state = TEXT
          n = n + 1
          out[n] = "\t"
        elseif b >= 128 then
          -- Not a sequence: the text goes on (a multi-byte character).
          state = TEXT
          i = i - 1
        end
        -- else an intermediate (0x20..0x2f), another ESC or a control: the sequence goes on
      elseif state == CSI then
        if b >= 64 and b <= 126 then
          state = TEXT
        elseif b == ESC then
          state = ESCAPE
        end
      elseif state == STRING then
        if b == BEL then
          state = TEXT
        elseif b == ESC then
          state = STRING_ESC
        end
      else -- STRING_ESC
        if b == 92 then
          state = TEXT
        elseif b ~= ESC then
          -- Not the end of the string but the start of the next sequence.
          state = ESCAPE
          i = i - 1
        end
      end
      i = i + 1
    end
  end
  self.state = state
  return table.concat(out)
end

--- Forget a sequence that was never closed (the writer is gone).
function Stream:reset()
  self.state = TEXT
  self.after_cr = false
end

--- A reader for a stream of blocks.
---@param opts? { cr_ends_line?: boolean }  `cr_ends_line`: a carriage return ends a line
---@return Lib.Logview.AnsiStream
function M.stream(opts)
  return setmetatable(
    { state = TEXT, cr_ends_line = (opts and opts.cr_ends_line) == true, after_cr = false },
    Stream
  )
end

--- `s` without control sequences, as one whole text.
---@param s string
---@return string
function M.strip(s)
  if not s:find(SPECIAL) then
    return s
  end
  return M.stream():feed(s)
end

return M
