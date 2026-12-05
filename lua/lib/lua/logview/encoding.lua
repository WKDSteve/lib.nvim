---@module 'lib.lua.logview.encoding'
--- A log's bytes as UTF-8 text: UTF-16 (BOM or not) decoded, UTF-8 kept (a
--- stray byte read as Windows-1252 on its own), a legacy code page read as
--- Windows-1252, NUL padding dropped, a file of NUL bytes (UTF-32, binary)
--- refused. `casedesk.logs` (`:Case ki logs`), the reading copy and casedesk-web
--- (`casedesk.web.api.decode`) read every log through `M.to_utf8`.
---
--- Pure: a string in, a string out.

local utf8 = require("lib.lua.strings.utf8")

local M = {}

--- Windows-1252 bytes 0x80-0x9F as code points (the rest of 0x80-0xFF is Latin-1,
--- the same code points); the five bytes it leaves undefined stay as they are.
local CP1252 = {
  [0x80] = 0x20AC,
  [0x82] = 0x201A,
  [0x83] = 0x0192,
  [0x84] = 0x201E,
  [0x85] = 0x2026,
  [0x86] = 0x2020,
  [0x87] = 0x2021,
  [0x88] = 0x02C6,
  [0x89] = 0x2030,
  [0x8A] = 0x0160,
  [0x8B] = 0x2039,
  [0x8C] = 0x0152,
  [0x8E] = 0x017D,
  [0x91] = 0x2018,
  [0x92] = 0x2019,
  [0x93] = 0x201C,
  [0x94] = 0x201D,
  [0x95] = 0x2022,
  [0x96] = 0x2013,
  [0x97] = 0x2014,
  [0x98] = 0x02DC,
  [0x99] = 0x2122,
  [0x9A] = 0x0161,
  [0x9B] = 0x203A,
  [0x9C] = 0x0153,
  [0x9E] = 0x017E,
  [0x9F] = 0x0178,
}

--- The UTF-8 form of every byte of 0x80-0xFF read as Windows-1252.
---@type table<string, string>
local CP1252_TO_UTF8 = {}
for byte = 0x80, 0xFF do
  CP1252_TO_UTF8[string.char(byte)] = utf8.encode(CP1252[byte] or byte)
end

--- The continuation bytes that must follow a lead byte, by sequence length - 1.
local CONTINUATION =
  { "^[\128-\191]", "^[\128-\191][\128-\191]", "^[\128-\191][\128-\191][\128-\191]" }

--- `s` as UTF-8: a sequence that is valid in structure (every lead byte followed
--- by its continuation bytes; overlong forms and surrogates are not rejected,
--- the question is "UTF-8 or a legacy code page", not a validation) stays, and
--- every byte that is part of none is read as Windows-1252. One stray legacy
--- byte, or a sequence cut at the end, leaves the umlauts of a UTF-8 log as they
--- are instead of turning each of them into mojibake; a log in a legacy code
--- page, where a high byte almost never has its continuation bytes, comes out
--- the same as when it is read as Windows-1252 whole.
---@param s string
---@return string
local function repair_utf8(s)
  local parts, copied, pos = nil, 1, 1
  while true do
    local i = s:find("[\128-\255]", pos)
    if not i then
      break
    end
    local b = s:byte(i)
    local len = (b >= 0xF0 and 4) or (b >= 0xE0 and 3) or (b >= 0xC2 and 2) or nil
    if len and b <= 0xF4 and s:find(CONTINUATION[len - 1], i + 1) then
      pos = i + len
    else
      parts = parts or {}
      parts[#parts + 1] = s:sub(copied, i - 1)
      parts[#parts + 1] = CP1252_TO_UTF8[s:sub(i, i)]
      copied, pos = i + 1, i + 1
    end
  end
  if not parts then
    return s
  end
  parts[#parts + 1] = s:sub(copied)
  return table.concat(parts)
end

--- The UTF-16 byte order of `s`, from its BOM or, without one, from NUL bytes
--- that sit on one parity of the first bytes only (ASCII text in UTF-16 is every
--- other byte NUL).
---@param s string
---@return "le"|"be"|nil order
---@return integer start  where the text begins (after a BOM)
local function utf16_order(s)
  local bom = s:sub(1, 2)
  if bom == "\255\254" then
    return "le", 3
  end
  if bom == "\254\255" then
    return "be", 3
  end
  local even, odd, sample = 0, 0, s:sub(1, 2048)
  local pos = sample:find("\0", 1, true)
  while pos do
    if pos % 2 == 0 then
      even = even + 1
    else
      odd = odd + 1
    end
    pos = sample:find("\0", pos + 1, true)
  end
  if even + odd < #sample / 4 or (even > 0 and odd > 0) then
    return nil, 1
  end
  return even > 0 and "le" or "be", 1
end

--- UTF-16 to UTF-8, by hand: `vim.iconv` crashes Neovim on a lone surrogate. An
--- unpaired surrogate becomes U+FFFD, a dangling odd byte is dropped.
---@param s string
---@param order "le"|"be"
---@param start integer
---@return string
local function utf16_to_utf8(s, order, start)
  local out, n, high = {}, 0, nil
  ---@param code integer
  local function emit(code)
    n = n + 1
    out[n] = code < 0x80 and string.char(code) or utf8.encode(code)
  end
  local last = #s - (#s - start + 1) % 2
  -- Chunks of an even size keep the pairs together and stay below the number of
  -- values `string.byte` may return.
  for from = start, last, 4096 do
    local bytes = { s:byte(from, math.min(from + 4095, last)) }
    for k = 1, #bytes, 2 do
      local unit = order == "le" and bytes[k + 1] * 256 + bytes[k] or bytes[k] * 256 + bytes[k + 1]
      if high and unit >= 0xDC00 and unit <= 0xDFFF then
        emit(0x10000 + (high - 0xD800) * 0x400 + (unit - 0xDC00))
        high = nil
      else
        if high then
          emit(0xFFFD)
        end
        high = nil
        if unit >= 0xD800 and unit <= 0xDBFF then
          high = unit
        elseif unit >= 0xDC00 and unit <= 0xDFFF then
          emit(0xFFFD)
        else
          emit(unit)
        end
      end
    end
  end
  if high then
    emit(0xFFFD)
  end
  return table.concat(out)
end

--- The share of NUL bytes up to which a file still is text with a defect (a
--- stray byte, padding after a crash) and not UTF-32 or a binary.
local MAX_NUL_SHARE = 0.01

--- A log's bytes as UTF-8 text the scrubber can read. A UTF-16 file (a
--- PowerShell redirect writes one) is NUL between every character, so no scrub
--- pattern would see anything in it; a file in a legacy code page is invalid
--- UTF-8 and makes the request body invalid. UTF-16 is decoded (BOM or not),
--- UTF-8 is kept (a stray byte in it is read as Windows-1252 on its own), a
--- legacy code page is read as Windows-1252, NUL padding at the end and a
--- hundredth of NUL bytes inside are dropped, and a file with more NUL bytes
--- (UTF-32, binary) is refused rather than sent unmasked.
---@param content string
---@return string|nil text
---@return string|nil err  why the file cannot be used
function M.to_utf8(content)
  if content:sub(1, 3) == "\239\187\191" then
    content = content:sub(4)
  end
  local order, start = utf16_order(content)
  if order then
    content = utf16_to_utf8(content, order, start)
  end
  if content:find("\0", 1, true) then
    -- Up to the last byte that is none: anchored, so that a NUL run in the middle
    -- of the file is not rescanned from each of its bytes (`%z+$` unanchored
    -- took 17 s for a run of 100 kB).
    local _, last = content:find("^.*[^%z]")
    content = last and content:sub(1, last) or ""
    local nuls = select(2, content:gsub("%z", ""))
    if content == "" or nuls > #content * MAX_NUL_SHARE then
      return nil, "contains NUL bytes: not text (UTF-32, binary, damaged UTF-16)"
    end
    content = content:gsub("%z", "")
  end
  return repair_utf8(content), nil
end

return M
