---@module 'lib.lua.strings.core'
--- String helpers: trimming, splitting, joining, casing, padding, indenting.

local S = {}

---Trim leading and trailing whitespace, in linear time. The usual
---`s:gsub("%s+$", "")` retries the rest of a whitespace run from every byte
---inside it, so one value with 40 000 spaces in the middle cost seconds (SEC-32);
---this walks the trailing run once. Non-string input trims to `""`.
---@nodiscard
---@param s any
---@return string
function S.trim(s)
  if type(s) ~= "string" then
    return ""
  end
  local first = s:find("%S")
  if not first then
    return ""
  end
  local last = #s
  while last > first and s:find("^%s", last) do
    last = last - 1
  end
  return s:sub(first, last)
end

---Trim trailing whitespace only (leading indentation is kept), in linear time.
---Non-string input gives `""`.
---@nodiscard
---@param s any
---@return string
function S.rtrim(s)
  if type(s) ~= "string" then
    return ""
  end
  local last = #s
  while last > 0 and s:find("^%s", last) do
    last = last - 1
  end
  return s:sub(1, last)
end

---@nodiscard
---@param s string
---@param prefix string
---@return boolean
function S.starts_with(s, prefix)
  return s:sub(1, #prefix) == prefix
end

---@nodiscard
---@param s string
---@param suffix string
---@return boolean
function S.ends_with(s, suffix)
  return suffix == "" or s:sub(-#suffix) == suffix
end

---@nodiscard
---@param s string
---@param needle string
---@return boolean
function S.contains(s, needle)
  return s:find(needle, 1, true) ~= nil
end

---@nodiscard
---@param s string
---@param sep string
---@return string[]
function S.split(s, sep)
  if sep == "" then
    return { s }
  end
  ---@type string[]
  local out = {}
  local i = 1
  while true do
    local a, b = s:find(sep, i, true)
    if not a then
      out[#out + 1] = s:sub(i)
      break
    end
    out[#out + 1] = s:sub(i, a - 1)
    i = b + 1
  end
  return out
end

---@nodiscard
---@param parts string[]
---@param sep string
---@return string
function S.join(parts, sep)
  return table.concat(parts, sep)
end

---@nodiscard
---@param s string
---@param from string
---@param to string
---@return string
function S.replace_all(s, from, to)
  if from == "" then
    return s
  end
  local res = {}
  local i = 1
  while true do
    local a, b = s:find(from, i, true)
    if not a then
      res[#res + 1] = s:sub(i)
      break
    end
    res[#res + 1] = s:sub(i, a - 1)
    res[#res + 1] = to
    i = b + 1
  end
  return table.concat(res)
end

---@nodiscard
---@param s string
---@return string|nil
function S.normalize_ws(s)
  local r = s:gsub("%s+", " ")
  r = r:gsub("^%s+", "")
  r = r:gsub("%s+$", "")
  return r
end

---@nodiscard
---@param s string
---@return string
function S.capitalize(s)
  if s == "" then
    return s
  end
  return s:sub(1, 1):upper() .. s:sub(2)
end

---@nodiscard
---@param s string
---@return string
function S.uncapitalize(s)
  if s == "" then
    return s
  end
  return s:sub(1, 1):lower() .. s:sub(2)
end

---@nodiscard
---@param s string
---@return string
function S.slugify(s)
  local t = s:lower()
  t = (t:gsub("[^%w%s%-_]", ""))
  t = (t:gsub("%s+", "-"))
  t = (t:gsub("%-+", "-"))
  return t
end

---@nodiscard
---@param s string
---@return string
function S.kebab_case(s)
  local t = s
  t = (t:gsub("%f[%w]%u", "-%1")) -- FooBar -> Foo-Bar
  t = (t:gsub("[%s_]+", "-")) -- space/underscore -> dash
  t = t:lower()
  t = (t:gsub("%-+", "-"))
  t = (t:gsub("^%-", "")):gsub("%-$", "")
  return t
end

---@nodiscard
---@param s string
---@return string
function S.snake_case(s)
  local t = s
  t = (t:gsub("%f[%w]%u", "_%1"))
  t = (t:gsub("[%s%-]+", "_"))
  t = t:lower()
  t = (t:gsub("_+", "_"))
  t = (t:gsub("^_", "")):gsub("_$", "")
  return t
end

---@nodiscard
---@param s string
---@return string
function S.camel_case(s)
  local words = {}
  for w in s:gmatch("[^%s%-%_]+") do
    words[#words + 1] = w:lower()
  end
  if #words == 0 then
    return ""
  end
  local parts = { words[1] }
  for i = 2, #words do
    local w = words[i]
    parts[#parts + 1] = w:sub(1, 1):upper() .. w:sub(2)
  end
  return table.concat(parts)
end

---@nodiscard
---@param s string
---@param width integer
---@return string
function S.pad_start(s, width)
  if #s >= width then
    return s
  end
  return string.rep(" ", width - #s) .. s
end

---@nodiscard
---@param s string
---@param width integer
---@return string
function S.pad_end(s, width)
  if #s >= width then
    return s
  end
  return s .. string.rep(" ", width - #s)
end

---@nodiscard
---@param s string
---@param width integer
---@return string
function S.pad_center(s, width)
  if #s >= width then
    return s
  end
  local total = width - #s
  local left = math.floor(total / 2)
  local right = total - left
  return string.rep(" ", left) .. s .. string.rep(" ", right)
end

---@nodiscard
---@param s string
---@param n integer
---@return string
function S.indent(s, n)
  local pad = string.rep(" ", n)
  return pad .. (s:gsub("\n", "\n" .. pad))
end

---@nodiscard
---@param s string
---@return string
function S.dedent(s)
  ---@type number
  local min = math.huge

  for line in (s .. "\n"):gmatch("(.-)\n") do
    -- `match` (not `find`) so this yields the matched substring itself, not
    -- a start/end index pair — `find` here previously returned the end
    -- index as a number, and `#` on that number raised on every call.
    local spaces = line:match("^ *")
    local count = #spaces
    if line:find("%S") then
      min = math.min(min, count)
    end
  end

  if min == math.huge or min == 0 then
    return s
  end

  -- Lua patterns have no `{n}` bounded-repetition quantifier (that's
  -- regex/PCRE syntax) — "[ ]{2}" previously matched the literal characters
  -- "{2}", not two spaces, so this gsub was a silent no-op. Build the
  -- run-of-`min`-spaces pattern by literal repetition instead.
  local lead = string.rep(" ", min)
  return (s:gsub("\n" .. lead, "\n"):gsub("^" .. lead, ""))
end

---@nodiscard
---@param s any
---@return boolean
function S.is_empty_or_space(s)
  if type(s) ~= "string" then
    return true
  end
  return s:find("%S") == nil
end

---Count lines in a string, blank ones included. A final newline ends the last line and starts no new one.
---@param s string
---@return integer
function S.count_lines(s)
  if s == "" then
    return 0
  end
  local _, newlines = s:gsub("\n", "")
  return s:sub(-1) == "\n" and newlines or newlines + 1
end

---`s` with every NUL byte replaced by an SOH (`"\1"`), for text that is about to go through a
---`vim.fn` function that only measures or splits it. A NUL in a Lua string reaches `vim.fn` as
---a Blob, and `strdisplaywidth()`, `strchars()`, `strcharpart()` and `split()` raise E976 on
---it. An SOH is one byte and one character as well, and drawn as wide (`^A` and `^@` are two
---cells), so offsets and widths come out as they would for the NUL: use it for the measuring,
---and keep the original for what is stored or handed back. The pattern is `%z`: `"\0"` matches
---nothing in LuaJIT. Anything that is not a string is returned as it is, and a string without
---a NUL costs one plain `find`.
---@nodiscard
---@param s any
---@return any
function S.nul_safe(s)
  if type(s) == "string" and s:find("\0", 1, true) then
    return (s:gsub("%z", "\1"))
  end
  return s
end

---Strip one leading UTF-8 byte order mark (EF BB BF), as PowerShell's `Out-File` writes it.
---Pure: no `vim`, so the wasmoon engines can use it too.
---@nodiscard
---@param s string
---@return string text  `s` without the BOM
---@return boolean had_bom
function S.strip_bom(s)
  if s:sub(1, 3) == "\239\187\191" then
    return s:sub(4), true
  end
  return s, false
end

---@type Lib.Strings.Core
return S
