---@module 'lib.nvim.anonymize.known'
--- Mask the exact strings a caller names (company, contact, file names), in any letter case.

local M = {}

--- Values shorter than this many bytes are only replaced as whole words by
--- `M.replace_known`, unless `opts.whole_below` says otherwise: "Al" or "Bo" must
--- not wreck "Align" or "Bolt".
M.SHORT_VALUE_BYTES = 4

--- Bytes that belong to a word: ASCII alphanumerics and every byte of a UTF-8
--- letter, so "Müller" is one word.
---@type table<integer, true>
local IS_WORD = {}
for b = 0, 255 do
  if string.char(b):find("^[%w\128-\255]$") then
    IS_WORD[b] = true
  end
end

---@type table<string, string>
local folded_chars = {}

--- One UTF-8 character, lower-cased by Vim (`MÜLLER` finds `Müller`). A fold that
--- changes the byte length (U+0130 becomes the one-byte "i", U+1E9E the two-byte
--- "ß") is skipped: the character stays as it is, so every offset in the folded
--- text is an offset in the original. Where Vim cannot be asked (`pcall`) the
--- character stays too, and nothing is remembered of that: ASCII is all there is.
---@param char string
---@return string
local function fold_char(char)
  local folded = folded_chars[char]
  if folded then
    return folded
  end
  local ok, lower = pcall(vim.fn.tolower, char)
  if not ok then
    return char
  end
  folded = #lower == #char and lower or char
  folded_chars[char] = folded
  return folded
end

--- `text` in lower case, byte for byte as long as `text`: ASCII by `lower()`, the
--- other letters one character at a time (only those cost a call, and a repeated
--- one is looked up). A position in the result is a position in `text`, which is
--- what lets `M.replace_known` search the folded text and cut the original.
---@param text string
---@return string
function M.fold_case(text)
  return (text:lower():gsub("[\194-\244][\128-\191]*", fold_char))
end

--- What to search for to find `value` in the folded text in any letter case: its own
--- fold, and for a value with a non-ASCII letter the fold of its lower- and upper-case
--- form where that differs. Vim folds some letters by what the whole word says, and
--- `fold_char` has to skip the ones whose fold changes the byte length: "İbrahim"
--- lower-cases to "ibrahim" (the text holds either), "Yılmaz" upper-cases to
--- "YILMAZ" (folded "yilmaz"), "Straße" to "STRAẞE" (the fold keeps its "ẞ"). An
--- ASCII value is found by its own fold alone.
---@param value string
---@return string[]
local function needles(value)
  local own = M.fold_case(value)
  local out, seen = { own }, { [own] = true }
  if not value:find("[\128-\255]") then
    return out
  end
  for _, case_form in ipairs({ vim.fn.tolower, vim.fn.toupper }) do
    local ok, form = pcall(case_form, value)
    form = ok and M.fold_case(form) or ""
    if form ~= "" and not seen[form] then
      seen[form] = true
      out[#out + 1] = form
    end
  end
  return out
end

---@class Lib.Anonymize.ReplaceKnownOpts
---@field whole_below? number  a value shorter than this many bytes (`M.SHORT_VALUE_BYTES` by default) only counts as a whole word; `math.huge` makes every value one
---@field frontier? boolean  a whole-word value is only checked at an end that is itself a word byte (a value like `Acme (DE)` ends in a non-word byte, so what stands behind it is no part of its word); by default both ends are checked whatever the value is made of

--- `text` with every place that holds one of `values`, in any letter case,
--- replaced by that value's placeholder. A short value ("Al", "Bo") only counts
--- as a whole word, so it cannot wreck unrelated words; a longer one anywhere,
--- because over-masking is the safe way to be wrong and "AcmeCorp" must not keep
--- its "Acme".
---
--- Every value is looked up in the ORIGINAL text, folded ONCE per call (`M.fold_case`
--- keeps the length, so every offset is valid in `text`): a text with hundreds of
--- attachments costs one search per name in text that is already folded, not a fold
--- of the whole text per name, and not a pass over the text per name and letter
--- case either.
---
--- That differs from replacing the values one after the other (the first version of
--- this function) in the ways below, each on purpose; a differential fuzz of the two,
--- over several alphabets, found no other:
---  * A placeholder is never searched itself -- a contact named "1" must not turn
---    `[Anhang 1]` into `[Anhang [Contact]]`, nor "ccou" `[Account]` into `[Ac[Contact]nt]`.
---  * Where two matches overlap ("Acme GmbH" inside the file "Acme GmbH Export.zip",
---    or only partly) they become ONE placeholder over the whole stretch, that of the
---    longer value, so neither value keeps a remainder behind.
---  * Of two values that are equal up to letter case, or equally long and overlapping,
---    the one that comes first in `values` wins: the sort was unstable and the pick
---    arbitrary. The same order decides two equally short values that touch ("1]"
---    with the values "1" and "]").
---  * A whole-word value is judged by the original text EXCEPT that a byte an earlier
---    match covers (a longer value's, or an equally long one that comes first) is no
---    word byte: "zipAcme" with the company Acme still masks a contact "zip"
---    (`[Contact][Account]`), as it did when the placeholder stood next to it.
---    Judging by the original alone would leave the name behind there, and what stays
---    would depend on which other values happen to be there.
---@param text string
---@param values { [1]: string, [2]: string }[]  `{ value, placeholder }`, in order of priority; the longest value is looked for first whatever the order, a value that is not a non-empty string is skipped
---@param opts? Lib.Anonymize.ReplaceKnownOpts
---@return string text
---@return integer count  how many placeholders were written (a stretch that two values share counts once)
function M.replace_known(text, values, opts)
  opts = opts or {}
  local whole_below = opts.whole_below or M.SHORT_VALUE_BYTES
  ---@type { [1]: string, [2]: string, [3]: integer }[]
  local ranked = {}
  for i, pair in ipairs(values) do
    if type(pair[1]) == "string" and pair[1] ~= "" then
      ranked[#ranked + 1] = { pair[1], pair[2], i }
    end
  end
  if #ranked == 0 then
    return text, 0
  end
  table.sort(ranked, function(a, b)
    if #a[1] ~= #b[1] then
      return #a[1] > #b[1]
    end
    return a[3] < b[3]
  end)

  local folded = M.fold_case(text)
  -- The shortest value is last. Only a whole-word value looks at its neighbours, and
  -- it comes after every longer one, so the bytes of those matches are all there is
  -- to keep, and nothing is kept when no value is a whole-word one at all.
  local covered = #ranked[#ranked][1] < whole_below and {} or nil
  ---@param pos integer
  ---@return boolean
  local function is_word_at(pos)
    local byte = text:byte(pos)
    return byte ~= nil and IS_WORD[byte] == true and not (covered and covered[pos])
  end
  ---@type integer[][]  `{ first byte, last byte, rank in ranked }`
  local spans = {}
  for rank, item in ipairs(ranked) do
    local whole = #item[1] < whole_below
    for _, needle in ipairs(needles(item[1])) do
      local lead = whole and (not opts.frontier or IS_WORD[needle:byte(1)] == true)
      local trail = whole and (not opts.frontier or IS_WORD[needle:byte(-1)] == true)
      local init = 1
      while true do
        local s, e = folded:find(needle, init, true)
        if not s then
          break
        end
        if (lead and is_word_at(s - 1)) or (trail and is_word_at(e + 1)) then
          init = s + 1
        else
          spans[#spans + 1] = { s, e, rank }
          if covered then
            for pos = s, e do
              covered[pos] = true
            end
          end
          init = e + 1
        end
      end
    end
  end
  if #spans == 0 then
    return text, 0
  end
  table.sort(spans, function(a, b)
    if a[1] ~= b[1] then
      return a[1] < b[1]
    end
    return a[3] < b[3]
  end)
  local out, from, i, count = {}, 1, 1, 0
  while i <= #spans do
    local s, e, rank = spans[i][1], spans[i][2], spans[i][3]
    i = i + 1
    while spans[i] and spans[i][1] <= e do
      e, rank = math.max(e, spans[i][2]), math.min(rank, spans[i][3])
      i = i + 1
    end
    out[#out + 1] = text:sub(from, s - 1)
    out[#out + 1] = ranked[rank][2]
    from = e + 1
    count = count + 1
  end
  out[#out + 1] = text:sub(from)
  return table.concat(out), count
end

--- Bytes of a word for `M.replace_forms`: ASCII alphanumerics and every byte of
--- a UTF-8 letter, the class `%f[%w\128-\255]` stands for.
---@param byte integer|nil
---@return boolean
local function is_word_byte(byte)
  return byte ~= nil and IS_WORD[byte] == true
end

---@param byte integer|nil
---@return boolean
local function is_lower(byte)
  return byte ~= nil and byte >= 97 and byte <= 122
end

---@param byte integer|nil
---@return boolean
local function is_upper(byte)
  return byte ~= nil and byte >= 65 and byte <= 90
end

--- The case of a two-byte letter beyond Latin-1 that has one, as Vim knows it:
--- `"upper"`, `"lower"` or `false`, remembered per letter, so a long text asks
--- Vim once per distinct letter. Latin Extended-A/B (lead bytes 0xC4-0xC9) and
--- Cyrillic (0xD0-0xD3) only. Where Vim cannot be asked (`pcall`) the letter has
--- no case, and nothing is remembered of that.
---@type table<string, "upper"|"lower"|false>
local letter_cases = {}

---@param lead integer|nil
---@param trail integer|nil
---@return "upper"|"lower"|false
local function letter_case(lead, trail)
  if lead == nil or trail == nil or trail < 0x80 or trail > 0xBF then
    return false
  end
  if not ((lead >= 0xC4 and lead <= 0xC9) or (lead >= 0xD0 and lead <= 0xD3)) then
    return false
  end
  local char = string.char(lead, trail)
  local known = letter_cases[char]
  if known ~= nil then
    return known
  end
  local ok_lower, lower = pcall(vim.fn.tolower, char)
  local ok_upper, upper = pcall(vim.fn.toupper, char)
  if not (ok_lower and ok_upper) then
    return false
  end
  known = lower ~= char and "upper" or upper ~= char and "lower" or false
  letter_cases[char] = known
  return known
end

--- Whether a capital starts at `pos`: an ASCII one, one of the Latin-1 block of
--- UTF-8 (`Ä Ö Ü À É ...`: 0xC3 then 0x80-0x9E, without the sign 0x97), or one
--- `letter_case` knows (`Ł Ś Ž Д ...`). With ASCII alone
--- "MüllerÖffnungszeiten" kept the name.
---@param text string
---@param pos integer
---@return boolean
local function upper_at(text, pos)
  local byte = text:byte(pos)
  if is_upper(byte) then
    return true
  end
  local next_byte = text:byte(pos + 1)
  if byte ~= 0xC3 then
    return letter_case(byte, next_byte) == "upper"
  end
  return next_byte ~= nil and next_byte >= 0x80 and next_byte <= 0x9E and next_byte ~= 0x97
end

--- Whether the letter that ends at `pos` is a small one: ASCII, the second byte
--- of a small letter of the Latin-1 block (`ä ö ü ß é ...`: 0xC3 then 0x9F-0xBF,
--- without the sign 0xB7), or of one `letter_case` knows (`ł ś ž д ...`).
---@param text string
---@param pos integer
---@return boolean
local function lower_ends_at(text, pos)
  local byte = text:byte(pos)
  if is_lower(byte) then
    return true
  end
  local lead = text:byte(pos - 1)
  if lead ~= 0xC3 then
    return letter_case(lead, byte) == "lower"
  end
  return byte ~= nil and byte >= 0x9F and byte <= 0xBF and byte ~= 0xB7
end

--- `text` with every form of every person replaced by `\20<n>\21` (`n` the
--- person's number), in ONE pass over the text instead of one search per form:
--- a mail log with thousands of people cost seconds per thousand before.
---
--- The result is the one the search per form gave (longest form first, each over
--- what the longer ones had left), or more masked: a form right behind its own
--- glued placeholder ("MüllerMüller") is found too, and a capital beyond ASCII
--- ends a glued form as an ASCII one does ("MüllerÖffnung", "KowalskiŁódź"):
---  * A form is case-sensitive and stands on its own: at an end that is a word
---    byte, the byte beside it is no word byte ("Ana" not in "Anaß", "Al" not in
---    "Align"). A form that ends in a non-word byte ("Jane D.") needs nothing.
---    Every byte of a UTF-8 letter is a word byte: with ASCII `%w` alone a name
---    beginning or ending in one was never replaced anywhere (`docs/EXTRACTION.md`
---    §4), and "Ana" matched inside "Anaß".
---  * A copy that lost its line breaks glues the name to the next word ("Jane
---    DoeContact phone"): a form of five bytes or more that ends in a lower-case
---    letter also ends where a capital follows it directly. "Max" of
---    "MaxRetries=5" is a setting, not the person.
---  * Where two places overlap, the longer form wins, of two equally long ones the
---    person found first. A placeholder counts as no word byte for its
---    neighbours, so a form directly behind a glued one is found as well
---    ("Jane DoeSmith": both names).
---
--- Candidates are only looked for where a form can start: at a word start, and
--- inside a word where a lower-case letter meets a capital (behind a glued form).
--- Each is looked up by the word it begins with, so the cost grows with the text
--- and the number of places a name stands, not with the number of forms.
---@param text string
---@param forms { s: string, n: integer }[]
---@return string text
---@return table<integer, true> hits  the people with at least one place replaced
function M.replace_forms(text, forms)
  ---@type table<string, { s: string, n: integer, rank: integer }[]>
  local by_word = {}
  ---@type { s: string, n: integer, rank: integer }[]
  local loose = {}
  local ranked = {}
  for _, f in ipairs(forms) do
    if type(f.s) == "string" and f.s ~= "" then
      ranked[#ranked + 1] = { s = f.s, n = f.n }
    end
  end
  table.sort(ranked, function(x, y)
    if #x.s ~= #y.s then
      return #x.s > #y.s
    end
    return x.n < y.n
  end)
  -- The same form twice (two people share a first name) is one entry, the first
  -- of them, as the rank order would pick anyway: a bucket only holds forms that
  -- differ.
  local seen = {}
  -- The longest first word of a form: no run in the text longer than that can be a key.
  local max_key = 0
  for rank, f in ipairs(ranked) do
    f.rank = rank
    if not seen[f.s] then
      seen[f.s] = true
      local word = f.s:match("^[%w\128-\255]+")
      if word then
        max_key = math.max(max_key, #word)
        by_word[word] = by_word[word] or {}
        table.insert(by_word[word], f)
      else
        loose[#loose + 1] = f
      end
    end
  end
  if #ranked == 0 then
    return text, {}
  end

  ---@type { s: integer, e: integer, f: table, inner: boolean, needs_next: boolean }[]
  local cands = {}
  ---@param f table
  ---@param s integer
  ---@param inner boolean
  local function try(f, s, inner)
    local e = s + #f.s - 1
    if text:sub(s, e) ~= f.s then
      return
    end
    local last = f.s:byte(-1)
    local after = text:byte(e + 1)
    -- An end inside a word: a glued form ends there for good; any other only
    -- counts when a longer form starts right behind it and leaves a placeholder
    -- there, which is settled once the longer ones are in.
    local needs_next = false
    if is_word_byte(last) and is_word_byte(after) then
      local glued = #f.s >= 5
        and lower_ends_at(f.s, #f.s)
        and upper_at(text, e + 1)
        and is_word_byte(f.s:byte(1))
      needs_next = not glued
    end
    cands[#cands + 1] = { s = s, e = e, f = f, inner = inner, needs_next = needs_next }
  end

  local len = #text
  local pos = 1
  while pos <= len do
    local s, e = text:find("[%w\128-\255]+", pos)
    if not s then
      break
    end
    -- The word start, then every place in the word where a capital follows a
    -- lower-case letter (where a glued form ends).
    local starts = { s }
    for i = s + 1, e do
      if upper_at(text, i) and lower_ends_at(text, i - 1) then
        starts[#starts + 1] = i
      end
    end
    for k, start in ipairs(starts) do
      local inner = k > 1
      -- The keys a form can begin with here: the run up to each later inner start,
      -- and the whole rest of the word -- none longer than the longest key, so a
      -- long token of mixed case ("aBaB...") costs a few looks per start, not one
      -- per later start.
      local stops = {}
      for j = k + 1, #starts do
        if starts[j] - start > max_key then
          break
        end
        stops[#stops + 1] = starts[j] - 1
      end
      if e - start + 1 <= max_key then
        stops[#stops + 1] = e
      end
      for _, stop in ipairs(stops) do
        local bucket = by_word[text:sub(start, stop)]
        if bucket then
          for _, f in ipairs(bucket) do
            try(f, start, inner)
          end
        end
      end
    end
    pos = e + 1
  end
  for _, f in ipairs(loose) do
    local init = 1
    while true do
      local s = text:find(f.s, init, true)
      if not s then
        break
      end
      -- `loose` forms begin with a non-word byte: no frontier in front of them.
      try(f, s, false)
      init = s + 1
    end
  end
  if #cands == 0 then
    return text, {}
  end

  table.sort(cands, function(a, b)
    if a.f.rank ~= b.f.rank then
      return a.f.rank < b.f.rank
    end
    return a.s < b.s
  end)
  local taken = {}
  local ends_at, starts_at = {}, {}
  local accepted = {}
  -- In rank order, the way one search per form went: a place counts when no
  -- longer form took any of its bytes, an inner start only behind a placeholder,
  -- and an end in the middle of a word only in front of one.
  for _, c in ipairs(cands) do
    local free = true
    for i = c.s, c.e do
      if taken[i] then
        free = false
        break
      end
    end
    if free and c.inner and not ends_at[c.s - 1] then
      free = false
    end
    if free and c.needs_next and not starts_at[c.e + 1] then
      free = false
    end
    if free then
      for i = c.s, c.e do
        taken[i] = true
      end
      ends_at[c.e], starts_at[c.s] = true, true
      accepted[#accepted + 1] = c
    end
  end
  table.sort(accepted, function(a, b)
    return a.s < b.s
  end)
  local out, from, hits = {}, 1, {}
  for _, c in ipairs(accepted) do
    out[#out + 1] = text:sub(from, c.s - 1)
    out[#out + 1] = "\20" .. c.f.n .. "\21"
    from = c.e + 1
    hits[c.f.n] = true
  end
  out[#out + 1] = text:sub(from)
  return table.concat(out), hits
end

return M
