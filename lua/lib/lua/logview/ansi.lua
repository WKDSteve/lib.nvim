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
--- Pure.

local M = {}

local ESC, BEL, LF, TAB = 27, 7, 10, 9

-- Where the reader is: in text, after an ESC, inside a CSI, inside a string (OSC, DCS, APC, PM, SOS), or
-- after an ESC inside a string (its end is `ESC \`).
local TEXT, ESCAPE, CSI, STRING, STRING_ESC = 1, 2, 3, 4, 5

-- A byte that is not plain text: every C0 control except tab and line feed, and DEL. Lua 5.1 and LuaJIT
-- write the zero byte of a pattern as `%z`, later versions as the byte itself.
local ZERO = ("\0"):find("%z") and "%z" or "\0"
local SPECIAL = "[" .. ZERO .. "\1-\8\11-\31\127]"

--- The opener of a string sequence after ESC: `]` (OSC), `P` (DCS), `_` (APC), `^` (PM), `X` (SOS).
---@param b integer
---@return boolean
local function opens_string(b)
  return b == 93 or b == 80 or b == 95 or b == 94 or b == 88
end

---@class Lib.Logview.AnsiStream
---@field state integer
local Stream = {}
Stream.__index = Stream

--- The text of the next block without its control sequences. A sequence the block ends in is finished by
--- a later block.
---@param chunk string
---@return string
function Stream:feed(chunk)
  local state = self.state
  if state == TEXT and not chunk:find(SPECIAL) then
    return chunk
  end
  local out, n = {}, 0
  local i, len = 1, #chunk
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
      if chunk:byte(at) == ESC then
        state = ESCAPE
      end
      i = at + 1
    else
      local b = chunk:byte(i)
      if b == LF then
        -- No sequence holds a line feed: one that was never closed ends with its line.
        state = TEXT
        n = n + 1
        out[n] = "\n"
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
end

--- A reader for a stream of blocks.
---@return Lib.Logview.AnsiStream
function M.stream()
  return setmetatable({ state = TEXT }, Stream)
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
