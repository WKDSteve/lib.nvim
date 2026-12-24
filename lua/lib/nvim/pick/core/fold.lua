---@module 'lib.nvim.pick.core.fold'
--- Characters as the matcher sees them: their class (blank, delimiter, lower, upper, ...), their lower-case
--- form, the plain letter behind a Latin letter with a diacritic, and the bonus a match earns for standing
--- where it stands. The classes and the bonus rules follow `src/algo/algo.go` of fzf v0.73.1
--- (https://github.com/junegunn/fzf, MIT License, Copyright (c) 2013-2026 Junegunn Choi).
---
--- ASCII is answered from tables. A character beyond ASCII asks Neovim once (`vim.fn.tolower`,
--- `vim.fn.charclass`) and is remembered, so this module must not be called from a fast event.

local M = {}

local byte = string.byte

M.WHITE = 0
M.NONWORD = 1
M.DELIMITER = 2
M.LOWER = 3
M.UPPER = 4
M.LETTER = 5
M.NUMBER = 6

local WHITE, NONWORD, DELIMITER, LOWER, UPPER, LETTER, NUMBER = 0, 1, 2, 3, 4, 5, 6

M.SCORE_MATCH = 16
M.GAP_START = -3
M.GAP_EXTENSION = -1
M.BONUS_BOUNDARY = 8
M.BONUS_CONSECUTIVE = 4

local BONUS_BOUNDARY = 8
local BONUS_NON_WORD = 8
local BONUS_CAMEL_123 = 7

---Lower-case form of an ASCII byte; every other byte is itself.
---@type table<integer, integer>
local LOW = {}
for b = 0, 255 do
  LOW[b] = b
end
for b = 65, 90 do
  LOW[b] = b + 32
end
M.LOW = LOW

-- ###########################################################################
-- beyond ASCII

---@type table<integer, integer> code point -> its lower-case code point
local lower_of = {}
---@type table<integer, integer> code point -> class
local class_of = {}
---@type table<integer, integer> code point -> the plain character it is matched as
local plain_of = {}

for target, cps in pairs(require("lib.nvim.pick.core.normalize_data")) do
  for i = 1, #cps do
    plain_of[cps[i]] = target
  end
end
M.plain_of = plain_of

---@param cp integer
---@return string
local function char(cp)
  return vim.fn.nr2char(cp, true)
end

---@param s string
---@return integer
local function first_cp(s)
  return vim.fn.char2nr(s, true)
end

setmetatable(lower_of, {
  __index = function(t, cp)
    local low = cp
    -- An undecodable byte (see `M.decode`) and a surrogate have no case.
    if cp < 0x110000 and not (cp >= 0xD800 and cp <= 0xDFFF) then
      local l = vim.fn.tolower(char(cp))
      -- A lower-case form of more than one character (U+0130) stays what it is: one character in, one out.
      if vim.fn.strchars(l) == 1 then
        low = first_cp(l)
      end
    end
    rawset(t, cp, low)
    return low
  end,
})
M.lower_of = lower_of

setmetatable(class_of, {
  __index = function(t, cp)
    -- Stays NONWORD: an undecodable byte, a surrogate, and private use (the icons of a patched font).
    local class = NONWORD
    local special = cp >= 0xF0000 or (cp >= 0xD800 and cp <= 0xF8FF)
    if not special then
      local c = char(cp)
      local vim_class = vim.fn.charclass(c)
      if vim_class == 0 then
        class = WHITE
      elseif vim_class == 1 or vim_class == 3 then
        class = NONWORD -- punctuation, emoji
      elseif vim.fn.tolower(c) ~= c then
        class = UPPER
      elseif vim.fn.toupper(c) ~= c then
        class = LOWER
      else
        class = LETTER
      end
    end
    rawset(t, cp, class)
    return class
  end,
})
M.class_of = class_of

-- ###########################################################################
-- schemes

---@class Lib.Pick.Core.Scheme
---@field name string
---@field class table<integer, integer> ASCII byte -> class
---@field bonus table<integer, integer> `prev_class * 7 + class` -> bonus
---@field initial integer Class taken for "before the first character".
---@field white integer Bonus of a word that starts after a blank (and of a match at the very start).
---@field path boolean The pathname tie-break applies.

---@param delimiters string
---@return table<integer, integer>
local function ascii_classes(delimiters)
  local class = {}
  for b = 0, 127 do
    local c = NONWORD
    if b >= 97 and b <= 122 then
      c = LOWER
    elseif b >= 65 and b <= 90 then
      c = UPPER
    elseif b >= 48 and b <= 57 then
      c = NUMBER
    elseif b == 32 or (b >= 9 and b <= 13) then
      c = WHITE
    end
    class[b] = c
  end
  for i = 1, #delimiters do
    class[byte(delimiters, i)] = DELIMITER
  end
  -- A byte of a longer UTF-8 sequence read as a byte: a letter, as good a guess as any for a scan that only
  -- wants to know where a word starts. The matcher decodes such a text before it scores it.
  for b = 128, 255 do
    class[b] = LETTER
  end
  return class
end

---@param white integer
---@param delimiter integer
---@return table<integer, integer>
local function bonus_matrix(white, delimiter)
  local bonus = {}
  for prev = WHITE, NUMBER do
    for class = WHITE, NUMBER do
      local b = 0
      local boundary = false
      if class >= NONWORD then
        if prev == WHITE then
          b, boundary = white, true
        elseif prev == DELIMITER then
          b, boundary = delimiter, true
        elseif prev == NONWORD then
          b, boundary = BONUS_BOUNDARY, true
        end
      end
      if not boundary then
        if (prev == LOWER and class == UPPER) or (prev ~= NUMBER and class == NUMBER) then
          b = BONUS_CAMEL_123
        elseif class == NONWORD or class == DELIMITER then
          b = BONUS_NON_WORD
        elseif class == WHITE then
          b = white
        end
      end
      bonus[prev * 7 + class] = b
    end
  end
  return bonus
end

---@type table<string, Lib.Pick.Core.Scheme>
local schemes = {
  -- fzf's own default: words after a blank count most, `/ , : ; |` separate.
  default = {
    name = "default",
    class = ascii_classes("/,:;|"),
    bonus = bonus_matrix(BONUS_BOUNDARY + 2, BONUS_BOUNDARY + 1),
    initial = WHITE,
    white = BONUS_BOUNDARY + 2,
    path = false,
  },
  -- `fzf --scheme=path`: the path separators separate, a name after one counts most. Both separators on
  -- every system (fzf takes only `/` outside Windows): a list of paths may come from anywhere.
  path = {
    name = "path",
    class = ascii_classes("/\\"),
    bonus = bonus_matrix(BONUS_BOUNDARY, BONUS_BOUNDARY + 1),
    initial = DELIMITER,
    white = BONUS_BOUNDARY,
    path = true,
  },
}

---@param name? string "default" (the default) or "path"
---@return Lib.Pick.Core.Scheme
function M.scheme(name)
  local scheme = schemes[name or "default"]
  if not scheme then
    error(("lib.nvim.pick.core: unknown scheme %q (default, path)"):format(tostring(name)), 3)
  end
  return scheme
end

-- ###########################################################################
-- text

---Whether `s` holds a byte beyond ASCII.
---@param s string
---@return boolean
function M.is_wide(s)
  return s:find("[\128-\255]") ~= nil
end

---Lower-case form of a whole string, beyond ASCII too.
---@param s string
---@return string
function M.lower(s)
  if M.is_wide(s) then
    if s:find("%z") then
      -- a NUL cannot be handed to a Vim function (E976): fold what lies between them
      return (s:gsub("[^%z]+", vim.fn.tolower))
    end
    return vim.fn.tolower(s)
  end
  return s:lower()
end

---Decode `s` into code points. A byte that starts no valid sequence becomes a unit of its own above the
---Unicode range (`0x110000 + byte`), so two broken texts still compare byte by byte.
---@param s string
---@param cps integer[] Filled from 1.
---@param offsets? integer[] `offsets[i]` = byte where unit `i` starts (1-based); `offsets[n + 1]` = `#s + 1`.
---@return integer n
function M.codepoints(s, cps, offsets)
  local n, i, len = 0, 1, #s
  while i <= len do
    local b = byte(s, i)
    local cp, size = b, 1
    if b >= 0x80 then
      local need = 0
      if b >= 0xF0 and b <= 0xF4 then
        cp, need = b - 0xF0, 3
      elseif b >= 0xE0 and b < 0xF0 then
        cp, need = b - 0xE0, 2
      elseif b >= 0xC2 and b < 0xE0 then
        cp, need = b - 0xC0, 1
      end
      local ok = need > 0 and i + need <= len
      if ok then
        for k = 1, need do
          local c = byte(s, i + k)
          if c < 0x80 or c > 0xBF then
            ok = false
            break
          end
          cp = cp * 64 + (c - 0x80)
        end
      end
      if ok then
        size = need + 1
      else
        cp = 0x110000 + b
      end
    end
    n = n + 1
    cps[n] = cp
    if offsets then
      offsets[n] = i
    end
    i = i + size
  end
  if offsets then
    offsets[n + 1] = len + 1
  end
  return n
end

---Decode `s` into what the matcher compares: per character the folded code point (lower-cased unless
---`case_sensitive`, without its diacritic if `normalize`) and its class.
---@param s string
---@param scheme Lib.Pick.Core.Scheme
---@param case_sensitive boolean
---@param normalize boolean
---@param units integer[] Out: folded code points.
---@param classes integer[] Out: classes.
---@param offsets integer[] Out: byte offsets, see `M.codepoints`.
---@return integer n
function M.decode(s, scheme, case_sensitive, normalize, units, classes, offsets)
  local n = M.codepoints(s, units, offsets)
  local ascii_class = scheme.class
  for i = 1, n do
    local cp = units[i]
    if cp < 128 then
      classes[i] = ascii_class[cp]
      if not case_sensitive then
        units[i] = LOW[cp]
      end
    else
      classes[i] = class_of[cp]
      if not case_sensitive then
        cp = lower_of[cp]
      end
      if normalize then
        cp = plain_of[cp] or cp
      end
      units[i] = cp
    end
  end
  return n
end

---The code points of a query term as the matcher compares them. The caller has lower-cased the term if it
---is not case sensitive; `normalize` strips diacritics (fzf does so only for a term typed without any).
---@param s string
---@param normalize boolean
---@return integer[] cps, boolean ascii
function M.pattern(s, normalize)
  local cps = {}
  local n = M.codepoints(s, cps)
  local ascii = true
  for i = 1, n do
    local cp = cps[i]
    if cp >= 128 then
      if normalize then
        cp = plain_of[cp] or cp
        cps[i] = cp
      end
      if cp >= 128 then
        ascii = false
      end
    end
  end
  return cps, ascii
end

---Whether a lower-cased term holds no letter with a diacritic (only then fzf matches it without regard to
---diacritics).
---@param s string
---@return boolean
function M.is_plain(s)
  if not M.is_wide(s) then
    return true
  end
  local cps = {}
  local n = M.codepoints(s, cps)
  for i = 1, n do
    if plain_of[cps[i]] then
      return false
    end
  end
  return true
end

return M
