---@module 'lib.nvim.pick.core.algo'
--- How well one term fits one text: the score, and where the match stands. A port of the matching functions of
--- fzf v0.73.1 (`src/algo/algo.go`: FuzzyMatchV2 with its fallback FuzzyMatchV1, ExactMatchNaive,
--- ExactMatchBoundary, PrefixMatch, SuffixMatch, EqualMatch; https://github.com/junegunn/fzf, MIT License,
--- Copyright (c) 2013-2026 Junegunn Choi), so a list is ranked the way `fzf` ranks it. `TESTS/pick_core_fzf_spec.lua`
--- holds the answers of the real program.
---
--- A text of plain ASCII is read byte by byte and rejected before anything is allocated or copied; a text with
--- a character beyond ASCII is decoded first (case and diacritics folded per character). Every function works
--- on module-level scratch arrays: one call at a time, and what `M.pos` and `M.offsets` hold is only good until
--- the next call.

local fold = require("lib.nvim.pick.core.fold")

local M = {}

local byte = string.byte
local LOW = fold.LOW
local class_of = fold.class_of
local WHITE, DELIMITER = fold.WHITE, fold.DELIMITER

local SCORE_MATCH = fold.SCORE_MATCH
local GAP_START = fold.GAP_START
local GAP_EXTENSION = fold.GAP_EXTENSION
local BONUS_BOUNDARY = fold.BONUS_BOUNDARY
local BONUS_CONSECUTIVE = fold.BONUS_CONSECUTIVE

--- fzf scores with the optimal alignment only while `#text * #term` fits its scratch memory (100 * 1024
--- cells) and the term is at most 1000 characters; beyond that it takes the first alignment it finds. The same
--- limits here, so a very long line or a very long term costs time in proportion to its length, never to the
--- product.
local MAX_CELLS = 100 * 1024
local MAX_TERM = 1000

-- Scratch, reused by every call.
---@type integer[] folded characters of the text (or of the window of it that can hold the match)
local T = {}
---@type integer[] their classes
local CL = {}
---@type integer[] bonus of each position
local B = {}
---@type integer[] first possible position of each term character
local F = {}
---@type integer[] score matrix, row by row
local H = {}
---@type integer[] length of the consecutive run ending at each cell
local C = {}
---@type integer[] byte offset of each character of a decoded text
local O = {}

--- Scratch that has grown beyond this many characters is given back after the call: one line of 10 MB would
--- otherwise keep hundreds of megabytes for the rest of the session.
local KEEP_SCRATCH = 64 * 1024

---The scratch holds a very long text: the next call drops it first.
local oversized = false

---Drop the scratch (the next call grows it again).
local function release()
  T, CL, B, F, H, C = {}, {}, {}, {}, {}, {}
  O = {}
  M.offsets = O
end

---Positions of the matched characters (in characters, 1-based, any order) after a call with `with_pos`.
---@type integer[]
M.pos = {}
---Byte offsets of the characters of the text just matched, if it was decoded (see `fold.codepoints`).
M.offsets = O

---@param cp integer
---@return boolean
local function is_space(cp)
  if cp < 128 then
    return cp == 32 or (cp >= 9 and cp <= 13)
  end
  return class_of[cp] == WHITE
end

---Copy bytes `from..to` of an ASCII text into the scratch arrays.
---@param text string
---@param from integer
---@param to integer
---@param cs boolean
---@param class table<integer, integer>
---@return integer n
local function fill_ascii(text, from, to, cs, class)
  local k = 0
  if cs then
    for i = from, to do
      local b = byte(text, i)
      k = k + 1
      T[k] = b
      CL[k] = class[b]
    end
  else
    for i = from, to do
      local b = byte(text, i)
      k = k + 1
      T[k] = LOW[b]
      CL[k] = class[b]
    end
  end
  return k
end

---Whether the characters of `P` occur in this order in an ASCII text, and between which bytes a match can
---stand: one byte before the first possible start (its class decides the bonus of the start) up to the last
---occurrence of the last character.
---@param text string
---@param P integer[]
---@param m integer
---@param cs boolean
---@return integer|nil from, integer|nil to
local function ascii_window(text, P, m, cs)
  local n = #text
  local pi, first, last = 1, 0, 0
  local p = P[1]
  if cs then
    for i = 1, n do
      if byte(text, i) == p then
        if pi == 1 then
          first = i
        end
        pi = pi + 1
        if pi > m then
          last = i
          break
        end
        p = P[pi]
      end
    end
  else
    for i = 1, n do
      if LOW[byte(text, i)] == p then
        if pi == 1 then
          first = i
        end
        pi = pi + 1
        if pi > m then
          last = i
          break
        end
        p = P[pi]
      end
    end
  end
  if pi <= m then
    return nil, nil
  end
  local to = last
  p = P[m]
  for i = n, last + 1, -1 do
    local b = byte(text, i)
    if (cs and b or LOW[b]) == p then
      to = i
      break
    end
  end
  return first > 1 and first - 1 or 1, to
end

---Score of the alignment that matches `P` greedily between `sidx` and `eidx - 1` (fzf's `calculateScore`).
---@param P integer[]
---@param sidx integer
---@param eidx integer Exclusive.
---@param scheme Lib.Pick.Core.Scheme
---@param with_pos boolean
---@return integer score, integer npos
local function calculate(P, sidx, eidx, scheme, with_pos)
  local bonus_of = scheme.bonus
  local pidx, score, in_gap, consecutive, first_bonus = 1, 0, false, 0, 0
  local prev = sidx > 1 and CL[sidx - 1] or scheme.initial
  local pos, npos = M.pos, 0
  for idx = sidx, eidx - 1 do
    local class = CL[idx]
    if T[idx] == P[pidx] then
      if with_pos then
        npos = npos + 1
        pos[npos] = idx
      end
      score = score + SCORE_MATCH
      local bonus = bonus_of[prev * 7 + class]
      if consecutive == 0 then
        first_bonus = bonus
      else
        -- a stronger boundary inside a run starts a run of its own
        if bonus >= BONUS_BOUNDARY and bonus > first_bonus then
          first_bonus = bonus
        end
        if bonus < first_bonus then
          bonus = first_bonus
        end
        if bonus < BONUS_CONSECUTIVE then
          bonus = BONUS_CONSECUTIVE
        end
      end
      if pidx == 1 then
        score = score + bonus * 2
      else
        score = score + bonus
      end
      in_gap = false
      consecutive = consecutive + 1
      pidx = pidx + 1
    else
      score = score + (in_gap and GAP_EXTENSION or GAP_START)
      in_gap = true
      consecutive = 0
      first_bonus = 0
    end
    prev = class
  end
  return score, npos
end

---The first alignment found, tightened from its end (fzf's FuzzyMatchV1): linear in the text.
---@param n integer
---@param P integer[]
---@param m integer
---@param scheme Lib.Pick.Core.Scheme
---@param with_pos boolean
---@param back boolean Read text and term from their ends: the last alignment instead of the first.
---@return integer|nil score, integer|nil sidx, integer|nil eidx, integer|nil npos
local function fuzzy_v1(n, P, m, scheme, with_pos, back)
  local pidx, sidx, eidx = 1, 0, 0
  for i = 1, n do
    if T[back and n - i + 1 or i] == P[back and m - pidx + 1 or pidx] then
      if sidx == 0 then
        sidx = i
      end
      pidx = pidx + 1
      if pidx > m then
        eidx = i + 1
        break
      end
    end
  end
  if eidx == 0 then
    return nil, nil, nil, nil
  end
  pidx = m
  for i = eidx - 1, sidx, -1 do
    if T[back and n - i + 1 or i] == P[back and m - pidx + 1 or pidx] then
      pidx = pidx - 1
      if pidx == 0 then
        sidx = i
        break
      end
    end
  end
  if back then
    sidx, eidx = n - eidx + 2, n - sidx + 2
  end
  local score, npos = calculate(P, sidx, eidx, scheme, with_pos)
  return score, sidx, eidx, npos
end

---The best alignment (fzf's FuzzyMatchV2, a modified Smith-Waterman): `n * m` cells.
---@param n integer
---@param P integer[]
---@param m integer
---@param scheme Lib.Pick.Core.Scheme
---@param with_pos boolean
---@param back boolean Of equally good alignments the last one instead of the first.
---@return integer|nil score, integer|nil sidx, integer|nil eidx, integer|nil npos
local function fuzzy_v2(n, P, m, scheme, with_pos, back)
  local bonus_of = scheme.bonus
  local pos = M.pos

  -- Bonus of every position, the first possible position of every term character, and the first row.
  local max_score, max_pos = 0, 0
  local pidx, last = 1, 0
  local pchar0, pchar = P[1], P[1]
  local prev_h0, prev_class, in_gap = 0, scheme.initial, false
  local f0 = 0
  for off = 1, n do
    local ch, class = T[off], CL[off]
    local bonus = bonus_of[prev_class * 7 + class]
    B[off] = bonus
    prev_class = class
    if ch == pchar then
      if pidx <= m then
        F[pidx] = off
        if pidx == 1 then
          f0 = off
        end
        pidx = pidx + 1
        pchar = P[pidx <= m and pidx or m]
      end
      last = off
    end
    if f0 > 0 then
      local h
      if ch == pchar0 then
        h = SCORE_MATCH + bonus * 2
        C[off - f0 + 1] = 1
        if m == 1 and (h > max_score or (back and h >= max_score)) then
          max_score, max_pos = h, off
          if not back and bonus >= BONUS_BOUNDARY then
            break
          end
        end
        in_gap = false
      else
        h = prev_h0 + (in_gap and GAP_EXTENSION or GAP_START)
        if h < 0 then
          h = 0
        end
        C[off - f0 + 1] = 0
        in_gap = true
      end
      H[off - f0 + 1] = h
      prev_h0 = h
    end
  end
  if pidx ~= m + 1 then
    return nil, nil, nil, nil
  end
  if m == 1 then
    if with_pos then
      pos[1] = max_pos
    end
    return max_score, max_pos, max_pos + 1, with_pos and 1 or 0
  end

  -- The other rows. No character of the term may be left out.
  local width = last - f0 + 1
  for pi = 2, m do
    local f = F[pi]
    local pch = P[pi]
    local row = (pi - 1) * width
    local gap = false
    H[row + f - f0] = 0
    for col = f, last do
      local j = col - f0 + 1
      local s1, consecutive = 0, 0
      local s2 = H[row + j - 1] + (gap and GAP_EXTENSION or GAP_START)
      if pch == T[col] then
        s1 = H[row - width + j - 1] + SCORE_MATCH
        local b = B[col]
        consecutive = C[row - width + j - 1] + 1
        if consecutive > 1 then
          local fb = B[col - consecutive + 1]
          if b >= BONUS_BOUNDARY and b > fb then
            -- a stronger boundary inside a run starts a run of its own
            consecutive = 1
          else
            if b < BONUS_CONSECUTIVE then
              b = BONUS_CONSECUTIVE
            end
            if b < fb then
              b = fb
            end
          end
        end
        if s1 + b < s2 then
          s1 = s1 + B[col]
          consecutive = 0
        else
          s1 = s1 + b
        end
      end
      C[row + j] = consecutive
      gap = s1 < s2
      local score = s1 > s2 and s1 or s2
      if score < 0 then
        score = 0
      end
      if pi == m and (score > max_score or (back and score >= max_score)) then
        max_score, max_pos = score, col
      end
      H[row + j] = score
    end
  end

  if not with_pos then
    -- fzf does not trace the match back here either: the start it reports is the first possible one.
    return max_score, f0, max_pos + 1, 0
  end

  local npos = 0
  local i, j = m, max_pos
  local prefer_match = true
  while true do
    local ri = i
    local row = (ri - 1) * width
    local j0 = j - f0 + 1
    local s = H[row + j0]
    local s1, s2 = 0, 0
    if i > 1 and j >= F[i] then
      s1 = H[row - width + j0 - 1]
    end
    if j > F[i] then
      s2 = H[row + j0 - 1]
    end
    if s > s1 and (s > s2 or (s == s2 and prefer_match)) then
      npos = npos + 1
      pos[npos] = j
      if i == 1 then
        break
      end
      i = i - 1
    end
    -- the cell below and to the right of the one this step read says whether the match went on there
    local below = ri < m and j + 1 >= F[ri + 1] and j + 1 <= last
    prefer_match = C[row + j0] > 1 or (below and C[row + width + j0 + 1] > 0) or false
    j = j - 1
  end
  return max_score, j, max_pos + 1, npos
end

---@param index integer
---@param scheme Lib.Pick.Core.Scheme
---@return integer
local function bonus_at(index, scheme)
  if index == 1 then
    return scheme.white
  end
  return scheme.bonus[CL[index - 1] * 7 + CL[index]]
end

---The term as one piece somewhere in the text; of several places the one with the best bonus at its start
---(fzf's ExactMatchNaive). `boundary`: only where a word starts and ends (ExactMatchBoundary).
---@param n integer
---@param P integer[]
---@param m integer
---@param scheme Lib.Pick.Core.Scheme
---@param boundary boolean
---@param back boolean Read text and term from their ends: of equally good places the last one.
---@return integer|nil score, integer|nil sidx, integer|nil eidx
local function exact(n, P, m, scheme, boundary, back)
  if n < m then
    return nil, nil, nil
  end
  local pidx, best_pos, bonus, bbonus, best_bonus = 0, 0, 0, 0, -1
  local index = 1
  while index <= n do
    -- `at` and `pat`: where this step reads in the text and in the term
    local at = back and n - index + 1 or index
    local pat = back and m - pidx or pidx + 1
    local ok = T[at] == P[pat]
    if ok then
      if pat == 1 then
        bonus = bonus_at(at, scheme)
      end
      if boundary then
        if not back then
          if pat == 1 then
            bbonus = bonus
          end
        elseif pat == m then
          bbonus = at < n and bonus_at(at + 1, scheme) or scheme.white
        end
        ok = bbonus >= BONUS_BOUNDARY
        if ok and pat == 1 then
          ok = at == 1 or CL[at - 1] <= DELIMITER
        end
        if ok and pat == m then
          ok = at == n or CL[at + 1] <= DELIMITER
        end
      end
    end
    if ok then
      pidx = pidx + 1
      if pidx == m then
        if bonus > best_bonus then
          best_pos, best_bonus = index, bonus
        end
        if bonus >= BONUS_BOUNDARY then
          break
        end
        index = index - (pidx - 1)
        pidx, bonus = 0, 0
      end
    else
      index = index - pidx
      pidx, bonus = 0, 0
    end
    index = index + 1
  end
  if best_pos == 0 then
    return nil, nil, nil
  end
  local sidx, eidx = best_pos - m + 1, best_pos + 1
  if back then
    sidx, eidx = n - best_pos + 1, n - best_pos + m + 1
  end
  local score
  if boundary then
    -- a word between underscores is a weaker word than one between blanks or separators
    score = bonus
    local deduct = bonus - BONUS_BOUNDARY + 1
    if sidx > 1 and T[sidx - 1] == 95 then
      score = score - (deduct + 1)
      deduct = 1
    end
    if eidx <= n and T[eidx] == 95 then
      score = score - deduct
    end
    score = score + SCORE_MATCH * m + scheme.white * (m + 1)
  else
    score = calculate(P, sidx, eidx, scheme, false)
  end
  return score, sidx, eidx
end

---@param n integer
---@param P integer[]
---@param m integer
---@param scheme Lib.Pick.Core.Scheme
---@return integer|nil score, integer|nil sidx, integer|nil eidx
local function prefix(n, P, m, scheme)
  local lead = 0
  if not is_space(P[1]) then
    while lead < n and CL[lead + 1] == WHITE do
      lead = lead + 1
    end
  end
  if n - lead < m then
    return nil, nil, nil
  end
  for i = 1, m do
    if T[lead + i] ~= P[i] then
      return nil, nil, nil
    end
  end
  return (calculate(P, lead + 1, lead + m + 1, scheme, false)), lead + 1, lead + m + 1
end

---@param n integer
---@param P integer[]
---@param m integer
---@param scheme Lib.Pick.Core.Scheme
---@return integer|nil score, integer|nil sidx, integer|nil eidx
local function suffix(n, P, m, scheme)
  local len = n
  if not is_space(P[m]) then
    while len > 0 and CL[len] == WHITE do
      len = len - 1
    end
  end
  local diff = len - m
  if diff < 0 then
    return nil, nil, nil
  end
  for i = 1, m do
    if T[diff + i] ~= P[i] then
      return nil, nil, nil
    end
  end
  return (calculate(P, diff + 1, len + 1, scheme, false)), diff + 1, len + 1
end

---@param n integer
---@param P integer[]
---@param m integer
---@param scheme Lib.Pick.Core.Scheme
---@return integer|nil score, integer|nil sidx, integer|nil eidx
local function equal(n, P, m, scheme)
  local lead, len = 0, n
  if not is_space(P[1]) then
    while lead < n and CL[lead + 1] == WHITE do
      lead = lead + 1
    end
  end
  if not is_space(P[m]) then
    while len > lead and CL[len] == WHITE do
      len = len - 1
    end
  end
  if len - lead ~= m then
    return nil, nil, nil
  end
  for i = 1, m do
    if T[lead + i] ~= P[i] then
      return nil, nil, nil
    end
  end
  return (SCORE_MATCH + scheme.white) * m + scheme.white, lead + 1, lead + m + 1
end

---Match one term against one text.
---@param text string
---@param wide boolean Whether `text` holds a byte beyond ASCII (`fold.is_wide`); the caller knows it per item.
---@param term Lib.Pick.Core.Term
---@param scheme Lib.Pick.Core.Scheme
---@param with_pos? boolean Fill `M.pos` with the positions of the matched characters (fuzzy terms only).
---@return integer|nil score nil: no match
---@return integer|nil from First matched character (1-based, in characters; without `with_pos` a fuzzy match reports the first possible start).
---@return integer|nil to One past the last matched character.
---@return integer|nil npos Number of entries in `M.pos` (0: the match is the whole range `from..to - 1`).
function M.match(text, wide, term, scheme, with_pos)
  if oversized then
    -- the call before this one grew the scratch for a very long text; its positions have been read by now
    oversized = false
    release()
  end
  if #text > KEEP_SCRATCH then
    oversized = true
  end
  local P, m = term.cps, term.n
  local typ = term.typ
  local cs = term.cs
  local n
  local shift = 0
  if wide then
    n = fold.decode(text, scheme, cs, term.normalize, T, CL, O)
    if n < m then
      return nil, nil, nil, nil
    end
  else
    if not term.ascii or #text < m then
      return nil, nil, nil, nil
    end
    if typ == "prefix" or typ == "suffix" or typ == "equal" then
      n = fill_ascii(text, 1, #text, cs, scheme.class)
    else
      -- the cheap way out for the many texts that cannot match at all
      local from, to = ascii_window(text, P, m, cs)
      if not from then
        return nil, nil, nil, nil
      end
      ---@cast to integer
      if typ == "fuzzy" then
        shift = from - 1
        n = fill_ascii(text, from, to, cs, scheme.class)
      else
        n = fill_ascii(text, 1, #text, cs, scheme.class)
      end
    end
  end

  -- fzf searches from the end whenever the pathname criterion breaks ties (core.go: `forward = false`), so
  -- that of equally good matches the one in the file name wins; here that criterion comes with the scheme
  local back = scheme.path
  local score, sidx, eidx, npos
  if typ == "fuzzy" then
    -- the limit counts the whole text, as fzf's does, not the window
    local full = wide and n or #text
    if full * m > MAX_CELLS or m > MAX_TERM then
      score, sidx, eidx, npos = fuzzy_v1(n, P, m, scheme, with_pos or false, back)
    else
      score, sidx, eidx, npos = fuzzy_v2(n, P, m, scheme, with_pos or false, back)
    end
    if score and shift > 0 then
      sidx, eidx = sidx + shift, eidx + shift
      if npos and npos > 0 then
        local pos = M.pos
        for i = 1, npos do
          pos[i] = pos[i] + shift
        end
      end
    end
  elseif typ == "exact" then
    score, sidx, eidx = exact(n, P, m, scheme, false, back)
  elseif typ == "boundary" then
    score, sidx, eidx = exact(n, P, m, scheme, true, back)
  elseif typ == "prefix" then
    score, sidx, eidx = prefix(n, P, m, scheme)
  elseif typ == "suffix" then
    score, sidx, eidx = suffix(n, P, m, scheme)
  elseif typ == "equal" then
    score, sidx, eidx = equal(n, P, m, scheme)
  else
    error(("lib.nvim.pick.core: unknown term type %q"):format(tostring(typ)))
  end
  if not score then
    return nil, nil, nil, nil
  end
  return score, sidx, eidx, npos or 0
end

return M
