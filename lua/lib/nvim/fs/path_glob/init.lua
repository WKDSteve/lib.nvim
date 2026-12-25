---@module 'lib.nvim.fs.path_glob'
---@brief Path globs (LSP 3.17: `*`, `**`, `?`, `[ab]`, `[!a-z]`, `{a,b}`), the same on every Neovim.
---@description
--- Neovim 0.12's `vim.glob` refuses a broken glob and knows the whole syntax. The one of Neovim 0.11 takes `a/{x` or
--- `[ab` as a name, reads `[ab]` and `[!a]` as text and a `*` inside braces too: such a glob would be accepted and match
--- nothing. There the glob is checked and turned into a Vim regex here, and on 0.12 too where its `vim.glob` is off.
---
--- A character is one code point (`?`, `[...]`), a byte that is no UTF-8 counts as one that only equals itself.
---
--- Compile on the main loop (not in a fast callback); the matcher may be called in one.
---
--- Taken over from `rules.engine.path_glob` of rules.nvim.

local bit = require("bit")
local utf8 = require("lib.lua.strings.utf8")

local M = {}

---@alias Lib.Fs.PathGlob fun(path: string): boolean

--- Where the regex finds what is not ASCII: a code point this far up, a byte that is no UTF-8 behind all of them.
--- In its own place the regex engine takes a combining character as part of the one before it, and the lone byte
--- `E4` as the character U+00E4.
local CHARACTER, BYTE = 0x200000, 0x400000

--- The characters of a text, a byte that is no UTF-8 as one.
---@param text string
---@return string[]
local function chars(text)
  local out = {}
  local at = 1
  while at <= #text do
    local last = at + (utf8.valid_len(text, at) or 1) - 1
    out[#out + 1] = text:sub(at, last)
    at = last + 1
  end
  return out
end

--- The number of a character (one of `chars`) in the regex and in the paths it sees.
---@param ch string
---@return integer
local function number(ch)
  local byte = ch:byte()
  if byte < 0x80 then
    return byte
  end
  return #ch == 1 and BYTE + byte or CHARACTER + utf8.decode(ch)
end

--- A run of bytes above ASCII as the regex sees it: each number in the five-byte form of UTF-8.
---@param run string
---@return string
local function shifted(run)
  local out = chars(run)
  for i, ch in ipairs(out) do
    local n = number(ch)
    out[i] = string.char(
      0xF8 + bit.rshift(n, 24),
      0x80 + bit.band(bit.rshift(n, 18), 0x3F),
      0x80 + bit.band(bit.rshift(n, 12), 0x3F),
      0x80 + bit.band(bit.rshift(n, 6), 0x3F),
      0x80 + bit.band(n, 0x3F)
    )
  end
  return table.concat(out)
end

--- What stands left of a place: the beginning or a `/` (`**` may follow), a `*` (no `*` may follow), a `**`
--- that ends a branch of braces (the `/` it takes stands behind them), anything else.
---@alias Lib.Fs.PathGlob.Left "start"|"slash"|"star"|"globstar"|"other"

--- `[...]` as a regex, from the `[` at `at`.
---@param c string[]
---@param at integer
---@return string|nil regex  nil: not closed, a range that runs backwards, or a byte that is no UTF-8
---@return integer after
local function class(c, at)
  local from = at + 1
  local inverse = c[from] == "!"
  if inverse then
    from = from + 1
  end
  local items = {}
  local i = from
  while c[i] ~= "]" do
    if not c[i] then
      return nil, i
    end
    local low, high = number(c[i]), nil
    if c[i + 1] == "-" and c[i + 2] and c[i + 2] ~= "]" then
      high = number(c[i + 2])
      if high < low then
        return nil, i
      end
      i = i + 2
    end
    if (high or low) >= BYTE then
      return nil, i
    end
    items[#items + 1] = high and ([[\U%08x-\U%08x]]):format(low, high) or ([[\U%08x]]):format(low)
    i = i + 1
  end
  if #items == 0 then
    -- `[]` and `[!]` hold no character to match: the text itself
    return inverse and [=[\[!\]]=] or [=[\[\]]=], i + 1
  end
  -- never a `/`, also when a range spans it
  return ([[\%%(/\@!%s%s]\)]]):format(inverse and "[^" or "[", table.concat(items)), i + 1
end

-- defined below: a branch of braces is a run of elements again
local sequence

--- `{a,b}` as a regex, from the `{` at `at`.
---@param c string[]
---@param at integer
---@param left Lib.Fs.PathGlob.Left
---@param inside boolean  whether these braces stand in a branch of others
---@param after string|nil  the character behind those others
---@return string|nil regex  nil: not closed, or fewer than two branches
---@return integer after
---@return Lib.Fs.PathGlob.Left left
local function braces(c, at, left, inside, after)
  -- the closing brace: not one that is escaped or in a class
  local depth, close = 0, at
  repeat
    if c[close] == "\\" then
      close = close + 1
    elseif c[close] == "[" then
      repeat
        close = close + 1
      until c[close] == "]" or not c[close]
    elseif c[close] == "{" then
      depth = depth + 1
    elseif c[close] == "}" then
      depth = depth - 1
    end
    close = close + 1
  until depth == 0 or not c[close]
  if depth > 0 then
    return nil, at, left
  end
  -- what follows the group follows each branch; at the end of a branch that is what follows the outer group
  local behind = c[close]
  if inside and (behind == "," or behind == "}") then
    behind = after
  end
  local branches = {}
  local ends ---@type Lib.Fs.PathGlob.Left|nil
  local i = at
  repeat
    local regex, stop, ended = sequence(c, i + 1, left, true, behind)
    if not regex then
      return nil, at, left
    end
    branches[#branches + 1] = regex
    if ended == "star" or ends == "star" then
      ends = "star"
    elseif ended == "globstar" or ends == "globstar" then
      ends = "globstar"
    elseif ends and ends ~= ended then
      ends = "other"
    else
      ends = ended
    end
    i = stop
  until c[i] ~= ","
  if c[i] ~= "}" or #branches < 2 then
    return nil, at, left
  end
  return [[\%(]] .. table.concat(branches, [[\|]]) .. [[\)]], i + 1, ends --[[@as Lib.Fs.PathGlob.Left]]
end

--- A run of elements as a regex: the whole glob, or one branch of braces (up to its `,` or `}`).
---@param c string[]
---@param at integer
---@param left Lib.Fs.PathGlob.Left
---@param inside boolean
---@param after string|nil  the character behind the closing brace
---@return string|nil regex  nil: not a valid glob
---@return integer after
---@return Lib.Fs.PathGlob.Left left
function sequence(c, at, left, inside, after)
  local out = {}
  local i = at
  while c[i] do
    local ch = c[i]
    if inside and (ch == "," or ch == "}") then
      break
    end
    local regex ---@type string|nil
    if ch == "*" and c[i + 1] == "*" then
      -- a segment of its own, or nothing
      local behind = c[i + 2]
      if inside and (behind == "," or behind == "}") then
        behind = after
      end
      if (left ~= "start" and left ~= "slash") or (behind and behind ~= "/") then
        return nil, i, left
      end
      if c[i + 2] == "/" then
        regex, i, left = [[\%([^/]*/\)*]], i + 3, "slash"
      elseif behind then
        regex, i, left = [[.*]], i + 2, "globstar"
      else
        regex, i, left = [[.*]], i + 2, "star"
      end
    elseif ch == "*" then
      if left == "star" then
        return nil, i, left
      end
      regex, i, left = "[^/]*", i + 1, "star"
    elseif ch == "?" then
      regex, i, left = "[^/]", i + 1, "other"
    elseif ch == "[" then
      regex, i = class(c, i)
      left = "other"
    elseif ch == "{" then
      regex, i, left = braces(c, i, left, inside, after)
    elseif ch == "]" or ch == "}" then
      return nil, i, left
    elseif ch == "/" then
      if left == "slash" then
        return nil, i, left
      end
      -- behind such a `**` the `/` may be the one before it: `{lua/**,docs}/a` matches `lua/a`
      regex, i, left = left == "globstar" and [[\%(/\|/\@1<=\|^\)]] or "/", i + 1, "slash"
    else
      if ch == "\\" then
        i = i + 1
        ch = c[i]
        if not ch then
          return nil, i, left
        end
      end
      regex = ch:byte() < 0x80 and vim.fn.escape(ch, [[\.*^$~[]])
        or ([[\%%U%08x]]):format(number(ch))
      i, left = i + 1, "other"
    end
    if not regex then
      return nil, i, left
    end
    out[#out + 1] = regex
  end
  return table.concat(out), i, left
end

--- A glob as a Vim regex.
---@param glob string
---@return string|nil regex  nil: not a valid glob
local function to_regex(glob)
  -- protected: braces nested thousands deep overflow the stack of the reader
  local read, regex = pcall(sequence, chars(glob), 1, "start", false, nil)
  return read and regex or nil
end

---@param regex string|nil
---@return Lib.Fs.PathGlob|nil
local function matcher(regex)
  if not regex then
    return nil
  end
  -- engine 2 takes time linear in the path, however many `*` the glob has
  -- the flag `l` of 'cpoptions' would make the `\U` of a `[...]` plain letters
  local cpo = vim.o.cpoptions
  if cpo:find("l", 1, true) then
    vim.o.cpoptions = (cpo:gsub("l", ""))
  end
  local ok, compiled = pcall(vim.regex, [[\%#=2\C\m^\%(]] .. regex .. [[\)$]])
  if vim.o.cpoptions ~= cpo then
    vim.o.cpoptions = cpo
  end
  if not ok then
    return nil
  end
  return function(path)
    return compiled:match_str((path:gsub("[\128-\255]+", shifted))) ~= nil
  end
end

--- The matcher made here, whatever `vim.glob` can. Public for the spec, which holds the two to the same answers.
---@param glob string
---@return Lib.Fs.PathGlob|nil  nil: not a valid glob
function M.compile_own(glob)
  return matcher(to_regex(glob))
end

local strict ---@type boolean|nil

--- Whether `vim.glob` refuses what is no glob (Neovim 0.12). Public for the spec.
---@return boolean
function M.native()
  if strict == nil then
    strict = not pcall(vim.glob.to_lpeg, "[a")
  end
  return strict
end

--- Where the `vim.glob` of 0.12 is off, for a glob that is valid:
--- - `?` and `[!a]` take one byte, not one character;
--- - it refuses or misreads a `-` behind a class (`v[0-9]-*`, `{[ab],c}-x`), and a class inside braces is cut at its
---   `,` (`{a,[b,c]}`);
--- - it writes out every combination of several braces: the time doubles with each `{a,b}` (`{a,b}{a,b}...`);
--- - with a second run of `*` it misses names (`*b*b` does not match `bbab`);
--- - it finds a byte that is no UTF-8 inside a character too.
---@param glob string
---@return boolean
local function native_is_off(glob)
  return glob:find("?", 1, true) ~= nil
    or glob:find("[!", 1, true) ~= nil
    or (glob:find("[", 1, true) ~= nil and glob:find("[{\128-\255]") ~= nil)
    or glob:find("%].*%-") ~= nil
    or select(2, glob:gsub("{", "")) > 1
    or select(2, glob:gsub("%*+", "")) > 1
    or select(2, utf8.scrub(glob)) > 0
end

--- A matcher of whole paths, nil when `glob` is not a valid glob.
---@param glob string
---@return Lib.Fs.PathGlob|nil
function M.compile(glob)
  -- what is valid is decided here on every Neovim: `vim.glob` drops a broken branch of braces (`{a,[b}`) unsaid
  local regex = to_regex(glob)
  if not regex or not M.native() or native_is_off(glob) then
    return matcher(regex)
  end
  local ok, pattern = pcall(vim.glob.to_lpeg, glob)
  if not ok then
    return matcher(regex)
  end
  return function(path)
    return pattern:match(path) ~= nil
  end
end

return M
