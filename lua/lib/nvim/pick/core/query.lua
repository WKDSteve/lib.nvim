---@module 'lib.nvim.pick.core.query'
--- What was typed into a picker, taken apart. The syntax is fzf's extended search mode, read the way
--- `parseTerms` in `src/pattern.go` of fzf v0.73.1 reads it (https://github.com/junegunn/fzf, MIT License,
--- Copyright (c) 2013-2026 Junegunn Choi), quirks included, so a query means here what it means there:
---
--- | typed       | means                                                        |
--- | ----------- | ------------------------------------------------------------ |
--- | `abc`       | the characters in this order, anywhere (fuzzy)               |
--- | `'abc`      | `abc` as one piece (exact)                                   |
--- | `'abc'`     | `abc` as a whole word                                        |
--- | `^abc`      | starts with `abc`                                            |
--- | `abc$`      | ends with `abc`                                              |
--- | `^abc$`     | is `abc`                                                     |
--- | `!abc`      | does not hold `abc` as one piece (`!'abc`: not even fuzzily) |
--- | `a b`       | both                                                         |
--- | `a | b`     | either                                                       |
--- | `a\ b`      | `a b` with the blank                                         |
---
--- A word with an upper-case letter is case sensitive, any other is not (smart case, per word). A word typed
--- without diacritics ignores them.
---
--- Two additions fzf does not have, both off unless asked for:
--- * `name:abc` matches `abc` against the field `name` of an item, for the names in `opts.fields` only (any
---   other `word:` is text, so `std::sort` or `http:` still find something). `name:!abc` and `!name:abc` negate.
--- * `opts.location`: a word that ends in `:12` or `:12:5` names a line (and column); the rest of the word is
---   matched as usual. A trailing `:` while the number is still being typed is not matched either.

local fold = require("lib.nvim.pick.core.fold")

local M = {}

---@param s string
---@param prefix string
---@return boolean
local function starts(s, prefix)
  return s:sub(1, #prefix) == prefix
end

---@param s string
---@param suffix string
---@return boolean
local function ends(s, suffix)
  return suffix == "" or s:sub(-#suffix) == suffix
end

---Split at runs of blanks, like Go's `regexp.MustCompile(" +").Split(s, -1)`.
---@param s string
---@return string[]
local function split_blanks(s)
  local out, from = {}, 1
  while true do
    local a, b = s:find(" +", from)
    if not a then
      out[#out + 1] = s:sub(from)
      return out
    end
    out[#out + 1] = s:sub(from, a - 1)
    from = b + 1
  end
end

---@param sets Lib.Pick.Core.Term[][]
---@return string
local function key_of(sets)
  local parts = {}
  for i, set in ipairs(sets) do
    local terms = {}
    for j, t in ipairs(set) do
      terms[j] = table.concat({
        t.typ,
        t.inv and "!" or "",
        t.cs and "C" or "c",
        t.normalize and "n" or "N",
        t.field or "",
        t.text,
      }, "\1")
    end
    parts[i] = table.concat(terms, "\2")
  end
  return table.concat(parts, "\3")
end

---@param text string
---@param opts? Lib.Pick.Core.ParseOpts
---@return Lib.Pick.Core.Query
function M.parse(text, opts)
  if type(text) ~= "string" then
    error("lib.nvim.pick.core: parse expects a string, got " .. type(text), 2)
  end
  opts = opts or {}
  local case = opts.case or "smart"
  local normalize = opts.normalize ~= false
  local fuzzy = opts.fuzzy ~= false
  local field_names = {}
  for _, name in ipairs(opts.fields or {}) do
    field_names[name] = true
  end

  -- fzf: leading blanks go, trailing ones too unless the last one is escaped
  local str = (text:gsub("^ +", ""))
  local last = #str
  while last > 0 and str:byte(last) == 32 do
    last = last - 1
  end
  if last < #str then
    -- one blank stays behind a backslash: it is escaped
    str = str:sub(1, (last > 0 and str:byte(last) == 92) and last + 1 or last)
  end
  str = str:gsub("\\ ", "\t")

  ---@type Lib.Pick.Core.Term[][]
  local sets = {}
  ---@type Lib.Pick.Core.Term[]
  local set = {}
  local switch_set, after_bar = false, false
  ---@type Lib.Pick.Core.Location|nil
  local location
  local used_fields = {}

  for _, token in ipairs(split_blanks(str)) do
    local word = (token:gsub("\t", " "))
    local is_bar = false
    if #set > 0 and not after_bar and word == "|" then
      switch_set = false
      after_bar = true
      is_bar = true
    end
    if not is_bar then
      after_bar = false

      -- additions: a field, a location
      local field
      local bang, name, rest = word:match("^(!?)([%w_][%w_]+):(.*)$")
      if name and field_names[name] then
        field = name
        word = bang .. rest
      elseif opts.location and not starts(word, "!") then
        local path, line, col = word:match("^(.-):(%d+):(%d+):?$")
        if not path then
          path, line = word:match("^(.-):(%d+):?$")
        end
        if path then
          location = location or { line = tonumber(line), col = tonumber(col) }
          word = path
        elseif #word > 1 and ends(word, ":") then
          word = word:sub(1, -2) -- the number is still to come
        end
      end

      local lower = fold.lower(word)
      local cs = case == "respect" or (case == "smart" and word ~= lower)
      local normalize_term = normalize and fold.is_plain(lower)
      local txt = cs and word or lower
      local typ = fuzzy and "fuzzy" or "exact"
      local inv = false

      if starts(txt, "!") then
        inv = true
        typ = "exact"
        txt = txt:sub(2)
      end
      if txt ~= "$" and ends(txt, "$") then
        typ = "suffix"
        txt = txt:sub(1, -2)
      end
      -- fzf counts bytes here (`len(text) > 2`), and so does this
      if #txt > 2 and starts(txt, "'") and ends(txt, "'") then
        typ = "boundary"
        txt = txt:sub(2, -2)
      elseif starts(txt, "'") then
        -- flips what a bare word means
        if fuzzy and not inv then
          typ = "exact"
        else
          typ = "fuzzy"
        end
        txt = txt:sub(2)
      elseif starts(txt, "^") then
        typ = typ == "suffix" and "equal" or "prefix"
        txt = txt:sub(2)
      end

      if #txt > 0 then
        if switch_set then
          sets[#sets + 1] = set
          set = {}
        end
        local cps, ascii = fold.pattern(txt, normalize_term)
        set[#set + 1] = {
          typ = typ,
          inv = inv,
          text = txt,
          cs = cs,
          normalize = normalize_term,
          field = field,
          cps = cps,
          n = #cps,
          ascii = ascii,
        }
        if field then
          used_fields[field] = true
        end
        switch_set = true
      end
    end
  end
  if #set > 0 then
    sets[#sets + 1] = set
  end

  local sortable = false
  for _, s in ipairs(sets) do
    for _, t in ipairs(s) do
      if not t.inv then
        sortable = true
      end
    end
  end
  local fields = vim.tbl_keys(used_fields)
  table.sort(fields)

  ---@type Lib.Pick.Core.Query
  return {
    raw = text,
    sets = sets,
    empty = #sets == 0,
    sortable = sortable,
    location = location,
    fields = fields,
    key = key_of(sets),
  }
end

---Whether the characters of `a` occur in `b` in this order.
---@param a integer[]
---@param b integer[]
---@return boolean
local function subsequence(a, b)
  local i = 1
  for j = 1, #b do
    if a[i] == b[j] then
      i = i + 1
      if i > #a then
        return true
      end
    end
  end
  return #a == 0
end

---Whether `a` stands in `b` as one piece: `at` "start", "end" or anywhere.
---@param a integer[]
---@param b integer[]
---@param at? "start"|"end"
---@return boolean
local function piece(a, b, at)
  local na, nb = #a, #b
  if na > nb then
    return false
  end
  local first, last = 0, nb - na
  if at == "start" then
    last = 0
  elseif at == "end" then
    first = last
  end
  for off = first, last do
    local same = true
    for i = 1, na do
      if a[i] ~= b[off + i] then
        same = false
        break
      end
    end
    if same then
      return true
    end
  end
  return false
end

---Whether every text `new` matches is one `old` matches too.
---@param new Lib.Pick.Core.Term
---@param old Lib.Pick.Core.Term
---@return boolean
local function term_narrows(new, old)
  if new.inv or old.inv or new.field ~= old.field then
    return false
  end
  -- A case-sensitive term may refine one that was not (`ab` -> `aB`), never the other way round; a term that
  -- minds diacritics may refine one that did not.
  if old.cs and not new.cs then
    return false
  end
  if new.normalize and not old.normalize then
    return false
  end
  local a, b = old.cps, new.cps
  if not old.cs and new.cs then
    -- compare what `old` compared: lower case
    b = {}
    for i, cp in ipairs(new.cps) do
      b[i] = cp < 128 and fold.LOW[cp] or fold.lower_of[cp]
    end
  end
  if old.normalize and not new.normalize then
    local plain = {}
    for i, cp in ipairs(b) do
      plain[i] = fold.plain_of[cp] or cp
    end
    b = plain
  end
  local typ = old.typ
  if typ == "fuzzy" then
    -- whatever holds the new term in one piece or in order holds the old characters in order
    return subsequence(a, b)
  elseif typ == "exact" then
    return new.typ ~= "fuzzy" and piece(a, b)
  elseif typ == "prefix" then
    return (new.typ == "prefix" or new.typ == "equal") and piece(a, b, "start")
  elseif typ == "suffix" then
    return (new.typ == "suffix" or new.typ == "equal") and piece(a, b, "end")
  end
  return false
end

---Whether `new` can only match items `old` matched: then a run for `new` need not look at the others again
---(typing on: `eng` -> `engi`, or one more word). Says false when in doubt.
---@param new Lib.Pick.Core.Query
---@param old Lib.Pick.Core.Query
---@return boolean
function M.narrows(new, old)
  if old.empty then
    return true
  end
  if new.empty then
    return false
  end
  if new.key == old.key then
    return true
  end
  -- every set of `old` needs a set of `new` that is at least as strict
  for _, old_set in ipairs(old.sets) do
    local found = false
    for _, new_set in ipairs(new.sets) do
      -- an OR set or an inverse term only counts when it is the very same
      found = key_of({ new_set }) == key_of({ old_set })
        or (#old_set == 1 and #new_set == 1 and term_narrows(new_set[1], old_set[1]))
      if found then
        break
      end
    end
    if not found then
      return false
    end
  end
  return true
end

return M
