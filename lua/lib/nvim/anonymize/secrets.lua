---@module 'lib.nvim.anonymize.secrets'
--- Secrets: a password after a label, a token in a URL query, the user part of a URL.

local M = {}

--- `word` as a pattern that matches it in any letter case ("pwd" -> "[Pp][Ww][Dd]").
---@param word string
---@return string
local function any_case(word)
  return (word:gsub("%a", function(c)
    return "[" .. c:upper() .. c:lower() .. "]"
  end))
end

-- Labels whose value is a secret ("Passcode: kQ7p&X2m"), and URL query keys
-- ("...?pwd=..."): a meeting password or a token handed to an AI is a leak of
-- its own kind, whoever it belongs to.
local SECRET_LABELS = { "passcode", "password", "passwort", "kennwort", "pin", "pwd" }
-- A query key ending in one of these is a secret, whatever comes before it ("X-Amz-Signature",
-- "client_secret", "access_token").
---@type string[]
M.QUERY_KEYS = {
  "pwd",
  "password",
  "passcode",
  "token",
  "sig",
  "signature",
  "secret",
  "credential",
  "apikey",
  "api_key",
}
local SECRET_QUERY_KEYS = M.QUERY_KEYS

-- Bytes of the user part of a URL ("user:password"), up to its "@".
local USERINFO_BYTE = {}
for b = 0, 255 do
  USERINFO_BYTE[b] = string.char(b):find("^[^%s/@\"'<>]$") ~= nil
end
-- A user part longer than this is none (a "://" in running text).
local USERINFO_REACH = 200

--- The user part of a URL with a password ("ftp://svc:Hunter2@host"),
--- replaced by `[Secret]` as a whole: a login and its password. Found from each
--- "://" and read forward a bounded stretch, so the scan stays linear.
---@param text string
---@return string redacted
---@return integer count
function M.userinfo(text)
  local parts, copied, pos, count = {}, 1, 1, 0
  while true do
    local s = text:find("://", pos, true)
    if not s then
      break
    end
    local i = s + 3
    local last = math.min(#text, i + USERINFO_REACH)
    while i <= last and USERINFO_BYTE[text:byte(i)] do
      i = i + 1
    end
    local userinfo = text:sub(s + 3, i - 1)
    if text:sub(i, i) == "@" and userinfo:find(":", 1, true) and not userinfo:find("^:") then
      parts[#parts + 1] = text:sub(copied, s + 2)
      parts[#parts + 1] = "[Secret]"
      count = count + 1
      copied = i
    end
    pos = s + 3
  end
  if count == 0 then
    return text, 0
  end
  parts[#parts + 1] = text:sub(copied)
  return table.concat(parts), count
end

-- The opener of each closing bracket.
local BRACKET_OPENER = { [")"] = "(", ["]"] = "[", ["}"] = "{" }
-- How far back an open bracket before a label is looked for: a bound, so
-- many labels on one long line stay linear. Farther back the rest of the line goes.
local BRACKET_REACH = 200

--- Whether `closer` (`)`, `]`, `}`) closes a bracket that was opened on the line
--- before `pos` (at most `BRACKET_REACH` bytes back) and is still open there:
--- `(Passwort: ) x` -- the value is empty and the `)` and what follows it stand
--- outside the label. Farther back it is not looked for: the value is masked.
---@param text string
---@param pos integer
---@param closer string
---@return boolean
local function closes_open_bracket(text, pos, closer)
  local open, close = BRACKET_OPENER[closer]:byte(), closer:byte()
  local depth = 0
  for i = pos - 1, math.max(1, pos - BRACKET_REACH), -1 do
    local b = text:byte(i)
    if b == 10 or b == 13 then
      return false
    end
    if b == close then
      depth = depth + 1
    elseif b == open then
      if depth == 0 then
        return true
      end
      depth = depth - 1
    end
  end
  return false
end

-- The closer of each opening bracket.
local BRACKET_CLOSER = { ["("] = ")", ["["] = "]", ["{"] = "}" }

--- The closer of the innermost bracket that was opened on the line before `pos`
--- (at most `BRACKET_REACH` bytes back) and is still open there
--- ("note (Kennwort: x) z" -> ")"), or nil.
---@param text string
---@param pos integer
---@return string?
local function enclosing_closer(text, pos)
  local depth = { [")"] = 0, ["]"] = 0, ["}"] = 0 }
  for i = pos - 1, math.max(1, pos - BRACKET_REACH), -1 do
    local c = text:sub(i, i)
    if c == "\n" or c == "\r" then
      return nil
    end
    if depth[c] then
      depth[c] = depth[c] + 1
    elseif BRACKET_CLOSER[c] then
      local closer = BRACKET_CLOSER[c]
      if depth[closer] == 0 then
        return closer
      end
      depth[closer] = depth[closer] - 1
    end
  end
  return nil
end

--- Where a secret in a bracket ends: the byte before the closer that matches the
--- open bracket ("x) z" -> the "x"), nested pairs of the same kind inside. The
--- first byte always belongs to the value ("(Passwort: )Xy9#z!)": it starts with
--- the closer). That closer must end the value -- the end of the line, a blank,
--- punctuation or another closer follows it -- else it is part of the password
--- ("(Kennwort: Xy)9#z) note": the secret goes on to the second ")"). Nil when
--- no such closer is before `last`: the rest of the line goes.
---@param text string
---@param first integer  first byte of the value
---@param last integer  last byte of the line
---@param closer string
---@return integer?
local function bracketed_end(text, first, last, closer)
  local open, close = BRACKET_OPENER[closer]:byte(), closer:byte()
  local depth = 0
  for i = first + 1, last do
    local b = text:byte(i)
    if b == close then
      if depth == 0 then
        if i == last or text:find("^[%s,;.)%]}]", i + 1) then
          return i - 1
        end
      else
        depth = depth - 1
      end
    elseif b == open then
      depth = depth + 1
    end
  end
  return nil
end

--- The values after one label and separator pattern, replaced by `[Secret]`.
--- One scan forward: each value ends at the end of its line or, for a label in
--- a bracket, at the matching closer, and the search goes on behind it.
---@param text string
---@param pattern string  label and separator, captured
---@return string redacted
---@return integer count
---@return integer fresh  of `count`, the masks of a value that is more than `[Secret]` of an earlier pass
local function mask_after_label(text, pattern)
  local parts, copied, pos, count, fresh = {}, 1, 1, 0, 0
  local eol = 0
  while true do
    local s, _, prefix, first = text:find(pattern .. "()[^%s%[]", pos)
    if not s then
      break
    end
    if first > eol then
      eol = (text:find("\n", first, true) or #text + 1) - 1
    end
    local c = text:sub(first, first)
    -- The closer must end the value: "(Passwort: )Xy9#z!)" goes on after it.
    local ends = first == eol or text:find("^[%s,;.]", first + 1) ~= nil
    if
      (ends and BRACKET_OPENER[c] and closes_open_bracket(text, s, c))
      or text:find("^[\"']%[Secret%][\"']", first)
    then
      pos = first
    else
      count = count + 1
      local closer = enclosing_closer(text, s)
      local last = closer and bracketed_end(text, first, eol, closer) or eol
      -- (a value that is nothing but placeholders and their quotes is that secret again)
      if text:sub(first, last):gsub("%[Secret%]", ""):find("[^%s\"'`,;]") then
        fresh = fresh + 1
      end
      parts[#parts + 1] = text:sub(copied, s - 1) .. prefix .. "[Secret]"
      copied = last + 1
      pos = last + 1
    end
  end
  if count == 0 then
    return text, 0, 0
  end
  parts[#parts + 1] = text:sub(copied)
  return table.concat(parts), count, fresh
end

--- Secrets after a label and in URL queries, replaced by `[Secret]`.
---@param text string
---@return string redacted
---@return integer count
---@return integer fresh  of `count`, the masks of a value that is more than `[Secret]` of an earlier pass
function M.redact(text)
  local count, fresh = 0, 0
  for _, label in ipairs(SECRET_LABELS) do
    -- "Passcode: x", "Password = x", "Password - x", not "Password managers:
    -- KeePass" or "the password is stored:". The rest of the line goes: a
    -- passphrase has blanks ("correct horse battery"). "=" only with a blank
    -- before it: "?pwd=x&from=y" is a query, the pass below takes its value.
    -- An empty value in brackets ("(Passwort: ) x") is none: the closer and the
    -- rest of the line stay, but only when the closer ends the value (a blank,
    -- punctuation or the end of the line follows it). So is the quoted placeholder
    -- of a log scrubber ('/password:"[Secret]" /y'): it is not masked twice.
    -- A label in a bracket ends its value at the matching closer: "(Kennwort: x)
    -- z" keeps ") z"; without that closer on the line the rest of it goes.
    for _, sep in ipairs({ "%s*:%s*", "%s+=%s*", "%s+%-%s+" }) do
      local n, f
      text, n, f = mask_after_label(text, "(%f[%a]" .. any_case(label) .. sep .. ")")
      count = count + n
      fresh = fresh + f
    end
  end
  for _, key in ipairs(SECRET_QUERY_KEYS) do
    local n
    -- (a value already "[Secret]" is not taken again)
    text, n = text:gsub(
      "([?&][%w%-_]*" .. any_case(key) .. "=)[^&%s\"'<>%]%)%[][^&%s\"'<>%]%)]*",
      "%1[Secret]"
    )
    count = count + n
    fresh = fresh + n
  end
  return text, count, fresh
end

-- Legal forms that end a company name ("Acme Widgets GmbH", "Foo Trading Pty Ltd").

return M
