---@module 'lib.lua.strings.links'
--- String helpers: URI decode, anchor normalization, simple scanners.

local M = {}

--- Minimal percent-decoding.
---@param s string
---@return string
function M.uri_decode(s)
  return (s:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

--- Looser, Unicode-friendly anchor normalization:
--- - strip leading '#' (any count)
--- - lowercase (Lua's lower is fine; leaves umlauts as-is, which is OK)
--- - remove only a small ASCII punctuation set; keep non-ASCII letters
--- - collapse whitespace to '-'; trim leading/trailing '-'
---@param s string
---@return string
function M.normalize_anchor(s)
  local a = s:gsub("^%s*#*", "")
  a = a:lower()
  -- remove only characters that commonly don't appear in MD anchors
  a = a:gsub("[\"'()%[%]{}.:;!?*,]", "")
  -- spaces/tabs → '-'
  a = a:gsub("%s+", "-")
  -- collapse multiple '-'
  a = a:gsub("%-+", "-")
  -- trim '-'
  a = a:gsub("^%-+", ""):gsub("%-+$", "")
  return a
end

--- Generic scheme detector.
---@param s string
---@return boolean
function M.has_scheme(s)
  return s:match("^[a-zA-Z][a-zA-Z0-9+.-]*:") ~= nil
end

--- Typical web urls.
---@param s string
---@return boolean
function M.is_web_url(s)
  return s:match("^https?://") or s:match("^ftp://") or s:match("^mailto:")
end

-- Typographic quotes and the no-break space end a URL; dashes and an ellipsis only when they trail it.
local URL_ENDS = { "“", "”", "„", "«", "»", "\194\160" }
local URL_TAILS = { "‘", "’", "…", "–", "—" }

---`url` without what belongs to the sentence around it: punctuation at the end, and a closing bracket the URL
---did not open (`.../Foo_(bar)` keeps its own).
---@param url string
---@return string
local function trim_url(url)
  while true do
    local last = url:sub(-1)
    local drop = last:match("[%.,;:']") and 1 or 0
    if last == ")" or last == "]" then
      local open = last == ")" and "%(" or "%["
      local _, opened = url:gsub(open, "")
      local _, closed = url:gsub("%" .. last, "")
      drop = closed > opened and 1 or 0
    end
    for _, mark in ipairs(URL_TAILS) do
      if url:sub(-#mark) == mark then
        drop = #mark
      end
    end
    if drop == 0 then
      return url
    end
    url = url:sub(1, -drop - 1)
  end
end

--- Naked URL or <autolink> under cursor.
---@param line string
---@param col integer
---@return string|nil
function M.url_under_cursor(line, col)
  local s, e = line:find("<https?://[^%s>]+>")
  if s and col >= s and col <= e then
    return line:sub(s + 1, e - 1)
  end
  local i = 1
  while true do
    -- bytes beyond ASCII are part of it (`/wiki/Über`); quotes, angle brackets and backticks are not
    local ss, ee = line:find('https?://[^%s%c<>"`]+', i)
    if not ss then
      break
    end
    for _, mark in ipairs(URL_ENDS) do
      local at = line:find(mark, ss, true)
      if at and at <= ee then
        ee = at - 1
      end
    end
    if col >= ss and col <= ee then
      return trim_url(line:sub(ss, ee))
    end
    i = ee + 1
  end
  return nil
end

---@type Lib.Strings.Links
return M
