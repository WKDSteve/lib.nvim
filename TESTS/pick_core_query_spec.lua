-- TESTS/pick_core_query_spec.lua — lib.nvim.pick.core.query: what a typed query is taken apart into
--
-- The syntax is fzf's extended search mode. Each block names the place in fzf v0.73.1 (`parseTerms` in
-- src/pattern.go unless said otherwise) whose behaviour it pins; what the terms then match is held against the
-- real program in pick_core_fzf_spec.lua. The two additions (fields, `file:line`) have no model in fzf.

return function(H)
  local query = require("lib.nvim.pick.core.query")

  ---A query as text: sets joined by " & ", the terms of a set by " | "; a term is `typ[!][C]:text`.
  local function show(text, opts)
    local q = query.parse(text, opts)
    local sets = {}
    for i, set in ipairs(q.sets) do
      local terms = {}
      for j, t in ipairs(set) do
        terms[j] = ("%s%s%s%s:%s"):format(
          t.field and (t.field .. "=") or "",
          t.typ,
          t.inv and "!" or "",
          t.cs and "C" or "",
          t.text
        )
      end
      sets[i] = table.concat(terms, " | ")
    end
    return table.concat(sets, " & "), q
  end

  local function is(text, want, opts)
    H.eq((show(text, opts)), want, ("parse %s"):format(vim.inspect(text)))
  end

  -- ── nothing typed ────────────────────────────────────────────────────────────────────────────────────────
  do
    local _, q = show("")
    H.ok(q.empty, "an empty query is empty")
    H.eq(q.sortable, false, "and ranks nothing")
    H.eq(#q.sets, 0)
    _, q = show("    ")
    H.ok(q.empty, "blanks alone are an empty query")
    -- a prefix sign with nothing behind it is no term (`if len(text) > 0`)
    for _, text in ipairs({ "'", "^", "!", "!'", "!^", "^$", "!$" }) do
      local shown, parsed = show(text)
      if text == "!$" then
        -- `!` makes it inverse, the text left is `$`, and a lone `$` is not a suffix sign
        H.eq(shown, "exact!:$", "`!$` is: no dollar sign")
      else
        H.ok(parsed.empty, ("%s alone is no term"):format(text))
      end
    end
  end

  -- ── the six kinds of term and their inverses ─────────────────────────────────────────────────────────────
  is("abc", "fuzzy:abc")
  is("'abc", "exact:abc")
  is("'abc'", "boundary:abc")
  is("^abc", "prefix:abc")
  is("abc$", "suffix:abc")
  is("^abc$", "equal:abc")
  is("!abc", "exact!:abc") -- an inverse term is exact unless quoted
  is("!'abc", "fuzzy!:abc") -- the quote flips: here back to fuzzy
  is("!^abc", "prefix!:abc")
  is("!abc$", "suffix!:abc")
  is("!^abc$", "equal!:abc")
  is("!'abc'", "boundary!:abc")

  -- ── the quirks of the order in which the signs are read ──────────────────────────────────────────────────
  -- `!` first, then a trailing `$`, then `'..'` / `'` / `^` (an else-chain: only one of the three)
  is("$", "fuzzy:$") -- `text != "$"`: a lone dollar is text
  is("$$", "suffix:$")
  is("a$$", "suffix:a$")
  is("'abc$", "exact:abc") -- the `$` is taken off, then the quote turns the suffix into a plain exact term
  is("'abc'$", "boundary:abc")
  is("^'abc", "prefix:'abc") -- only the first sign counts
  is("'^abc", "exact:^abc")
  is("^^abc", "prefix:^abc")
  is("!!abc", "exact!:!abc")
  is("a!b", "fuzzy:a!b") -- a sign inside a word is text
  is("a^b$c", "fuzzy:a^b$c")
  is("a'b", "fuzzy:a'b")
  -- `'x'` is a word only if something is between the quotes: fzf tests `len(text) > 2`
  is("''", "exact:'")
  is("'''", "boundary:'")
  is("'a'", "boundary:a")
  is("''a''", "boundary:'a'")
  -- that test counts bytes, so does this one
  is("'ä'", "boundary:ä")

  -- ── and / or ─────────────────────────────────────────────────────────────────────────────────────────────
  is("a b", "fuzzy:a & fuzzy:b")
  is("a | b", "fuzzy:a | fuzzy:b")
  is("a | b c", "fuzzy:a | fuzzy:b & fuzzy:c")
  is("a b | c", "fuzzy:a & fuzzy:b | fuzzy:c")
  is("a | b | c", "fuzzy:a | fuzzy:b | fuzzy:c")
  is("^a | b$ 'c", "prefix:a | suffix:b & exact:c")
  is("a|b", "fuzzy:a|b") -- the bar is a word of its own or it is text
  is("a |b", "fuzzy:a & fuzzy:|b")
  -- a bar is OR only behind a term and not behind another bar (`len(set) > 0 && !afterBar`)
  is("|", "fuzzy:|")
  is("| a", "fuzzy:| & fuzzy:a")
  is("a |", "fuzzy:a")
  is("a | | b", "fuzzy:a | fuzzy:| & fuzzy:b")
  is("a | ! b", "fuzzy:a | fuzzy:b") -- an empty term between them changes nothing: still one OR
  is("!a | b", "exact!:a | fuzzy:b")

  -- ── blanks ───────────────────────────────────────────────────────────────────────────────────────────────
  is("  a   b  ", "fuzzy:a & fuzzy:b")
  is("a\\ b", "fuzzy:a b") -- an escaped blank belongs to the word
  is("'a\\ b c", "exact:a b & fuzzy:c")
  is("a\\ ", "fuzzy:a ") -- a trailing escaped blank stays
  is("a\\  ", "fuzzy:a ") -- the blanks behind it go
  is("a\\  b", "fuzzy:a  & fuzzy:b")
  is("\\ a", "fuzzy: a")
  is("a\\b", "fuzzy:a\\b") -- a backslash before anything else is text
  is("a\tb", "fuzzy:a b") -- fzf turns `\ ` into a tab and every tab back into a blank: a typed tab is a blank
  do
    local _, a = show("a  b")
    local _, b = show(" a b ")
    H.eq(a.key, b.key, "the same terms are the same search, however they were typed")
    local _, c = show("a 'b")
    H.ok(a.key ~= c.key, "another kind of term is another search")
  end

  -- ── smart case, per word ─────────────────────────────────────────────────────────────────────────────────
  is("Foo", "fuzzyC:Foo")
  is("Foo bar", "fuzzyC:Foo & fuzzy:bar")
  is("'Foo | ^bar", "exactC:Foo | prefix:bar")
  is("ÄB", "fuzzyC:ÄB") -- an upper-case letter beyond ASCII counts
  is("ä1_", "fuzzy:ä1_")
  is("Foo", "fuzzy:foo", { case = "ignore" })
  is("foo", "fuzzyC:foo", { case = "respect" })
  is("FOO", "fuzzyC:FOO", { case = "respect" })

  -- ── letters with and without marks (src/algo/normalize.go) ───────────────────────────────────────────────
  do
    local _, q = show("cafe")
    H.eq(q.sets[1][1].normalize, true, "a word typed without marks ignores them in the text")
    _, q = show("café")
    H.eq(q.sets[1][1].normalize, false, "a word typed with a mark means it")
    _, q = show("cafe café")
    H.eq(q.sets[1][1].normalize, true, "decided per word")
    H.eq(q.sets[2][1].normalize, false)
    _, q = show("cafe", { normalize = false })
    H.eq(q.sets[1][1].normalize, false, "normalize = false turns it off")
  end

  -- ── exact mode (`fzf --exact`) ───────────────────────────────────────────────────────────────────────────
  is("abc", "exact:abc", { fuzzy = false })
  is("'abc", "fuzzy:abc", { fuzzy = false }) -- the quote flips here too
  is("!abc", "exact!:abc", { fuzzy = false })
  is("!'abc", "fuzzy!:abc", { fuzzy = false })

  -- ── what ranks ───────────────────────────────────────────────────────────────────────────────────────────
  do
    local _, q = show("!a")
    H.eq(q.sortable, false, "only inverse terms: nothing to rank by")
    H.eq(q.empty, false)
    _, q = show("!a !b | !c")
    H.eq(q.sortable, false)
    _, q = show("!a b")
    H.eq(q.sortable, true)
    _, q = show("!a | b")
    H.eq(q.sortable, true)
  end

  -- ── fields (an addition) ─────────────────────────────────────────────────────────────────────────────────
  do
    local opts = { fields = { "ext", "dir" } }
    is("ext:lua", "ext=fuzzy:lua", opts)
    is("ext:'lua", "ext=exact:lua", opts)
    is("ext:^lua$", "ext=equal:lua", opts)
    is("ext:!lua", "ext=exact!:lua", opts)
    is("!ext:lua", "ext=exact!:lua", opts)
    is("ext:lua | ext:md init", "ext=fuzzy:lua | ext=fuzzy:md & fuzzy:init", opts)
    is("ext:Lua", "ext=fuzzyC:Lua", opts)
    is("ext:", "", opts) -- the name alone, while the value is still to come: no term
    is("ext:a:b", "ext=fuzzy:a:b", opts)
    -- only the names that were asked for: any other `word:` is text
    is("foo:bar", "fuzzy:foo:bar", opts)
    is("std::sort", "fuzzy:std::sort", opts)
    is("http://x", "fuzzy:http://x", opts)
    is("EXT:lua", "fuzzyC:EXT:lua", opts)
    is(":lua", "fuzzy::lua", opts)
    is("ext:lua", "fuzzy:ext:lua") -- and none without `fields`
    local _, q = show("dir:src ext:lua x ext:md", opts)
    H.eq(
      vim.inspect(q.fields),
      vim.inspect({ "dir", "ext" }),
      "the fields a query uses, sorted, once"
    )
    _, q = show("x", opts)
    H.eq(#q.fields, 0)
  end

  -- ── file:line[:col] (an addition) ────────────────────────────────────────────────────────────────────────
  do
    local opts = { location = true }
    local shown, q = show("init.lua:12", opts)
    H.eq(shown, "fuzzy:init.lua")
    H.eq(q.location.line, 12)
    H.eq(q.location.col, nil)
    shown, q = show("init.lua:12:5", opts)
    H.eq(shown, "fuzzy:init.lua")
    H.eq(q.location.line, 12)
    H.eq(q.location.col, 5)
    -- while it is being typed the list must not jump: the colon and a half-typed column are not matched
    for _, text in ipairs({ "init.lua:", "init.lua:12:", "init.lua:12:5:" }) do
      shown = show(text, opts)
      H.eq(shown, "fuzzy:init.lua", text)
    end
    shown, q = show(":12", opts)
    H.eq(shown, "", "a line alone filters nothing")
    H.eq(q.empty, true)
    H.eq(q.location.line, 12)
    shown, q = show("lua 'init:7 spec", opts)
    H.eq(shown, "fuzzy:lua & exact:init & fuzzy:spec", "any word may carry it")
    H.eq(q.location.line, 7)
    shown, q = show("a:1 b:2", opts)
    H.eq(shown, "fuzzy:a & fuzzy:b")
    H.eq(q.location.line, 1, "the first one counts")
    shown, q = show("a:b", opts)
    H.eq(shown, "fuzzy:a:b", "no number: text")
    H.eq(q.location, nil)
    shown, q = show("a:1b", opts)
    H.eq(shown, "fuzzy:a:1b")
    H.eq(q.location, nil)
    shown, q = show("!a:12", opts)
    H.eq(shown, "exact!:a:12", "an inverse term names no place")
    H.eq(q.location, nil)
    shown, q = show("C:/x/init.lua:3", opts)
    H.eq(shown, "fuzzyC:C:/x/init.lua", "a drive letter is not a place")
    H.eq(q.location.line, 3)
    shown = show(":", opts)
    H.eq(shown, "fuzzy::", "a lone colon is text")
    -- off unless asked for
    shown, q = show("init.lua:12")
    H.eq(shown, "fuzzy:init.lua:12")
    H.eq(q.location, nil)
    -- the same search with another line is the same search
    local _, a = show("init:1", opts)
    local _, b = show("init:22", opts)
    H.eq(a.key, b.key)
    -- a field and a place together
    shown, q = show("ext:lua init:4", { location = true, fields = { "ext" } })
    H.eq(shown, "ext=fuzzy:lua & fuzzy:init")
    H.eq(q.location.line, 4)
  end

  -- ── Unicode, empty and very long input ───────────────────────────────────────────────────────────────────
  do
    local _, q = show("日本語 'Привет ^ñ$")
    H.eq(#q.sets, 3)
    H.eq(q.sets[1][1].n, 3, "a term counts characters, not bytes")
    H.eq(q.sets[2][1].cs, true)
    H.eq(q.sets[3][1].typ, "equal")
    -- a byte that is no UTF-8 is a character of its own and breaks nothing
    _, q = show("a\255b")
    H.eq(q.sets[1][1].n, 3)
    _, q = show("\255\254")
    H.eq(q.sets[1][1].n, 2)
    -- a NUL is a character like any other
    _, q = show("a\0b")
    H.eq(q.sets[1][1].n, 3)
    -- long: one word of 100 000 characters, and 20 000 words
    _, q = show(("x"):rep(100000))
    H.eq(q.sets[1][1].n, 100000)
    _, q = show(("ab "):rep(20000))
    H.eq(#q.sets, 20000)
    _, q = show((" | "):rep(5000))
    H.ok(#q.sets >= 1, "bars alone are text")
    _, q = show(("a | "):rep(5000))
    H.eq(#q.sets, 1)
    H.eq(#q.sets[1], 5000)
  end

  -- ── narrows: may the next run look only at what the last one found? ──────────────────────────────────────
  do
    local function narrows(new, old, opts)
      return query.narrows(query.parse(new, opts), query.parse(old, opts))
    end
    local yes = {
      { "abc", "ab" }, -- typed on
      { "xab", "ab" },
      { "axb", "ab" },
      { "ab c", "ab" }, -- one more word
      { "c ab", "ab" },
      { "abc", "" }, -- anything narrows nothing
      { "'abc", "ab" }, -- one piece holds the characters in order
      { "^abc", "ac" },
      { "'abc", "'bc" },
      { "'abc'", "'bc" },
      { "abc$", "'bc" },
      { "^abc", "^ab" },
      { "^abc$", "^ab" },
      { "abc$", "bc$" },
      { "^abc$", "bc$" },
      { "aB", "ab" }, -- minding the case is stricter
      { "'aB", "'ab" },
      { "café", "cafe" }, -- minding the mark is stricter
      { "a | b", "a | b" },
      { "a | b c", "a | b" },
      { "!a", "!a" },
      { "!a b", "!a" },
      { "  ab ", "ab" },
    }
    for _, pair in ipairs(yes) do
      H.eq(narrows(pair[1], pair[2]), true, ("%q narrows %q"):format(pair[1], pair[2]))
    end
    local no = {
      { "ab", "abc" }, -- a character less
      { "ba", "ab" },
      { "ac", "ab" },
      { "", "ab" },
      { "abc", "'ac" }, -- in order is not in one piece
      { "abc", "'abc" },
      { "'abc", "^ab" },
      { "'abc", "bc$" },
      { "^abc", "^bc" },
      { "abc$", "ab$" },
      { "'abc", "'abc'" }, -- a whole word is stricter than a piece
      { "ab", "aB" }, -- any case finds more than one case
      { "cafe", "café" },
      { "a | b", "a" }, -- an alternative finds more
      { "a", "a | b" }, -- an OR is only ever compared as a whole
      { "a | c", "a | b" },
      { "!ab", "!a" }, -- "holds no ab" is weaker than "holds no a"
      { "!a", "!ab" }, -- and an inverse term is only ever compared as a whole
      { "!a", "a" },
      { "a", "!a" },
      { "a", "a b" }, -- a word less
    }
    for _, pair in ipairs(no) do
      H.eq(narrows(pair[1], pair[2]), false, ("%q does not narrow %q"):format(pair[1], pair[2]))
    end
    local opts = { fields = { "ext" } }
    H.eq(narrows("ext:lua", "ext:lu", opts), true, "within a field")
    H.eq(narrows("ext:lua", "lu", opts), false, "a field is not the text")
    H.eq(narrows("lua", "ext:lu", opts), false)
  end

  -- ── blanks at the end, however many ──────────────────────────────────────────────────────────────────────
  do
    local parse = require("lib.nvim.pick.core.query").parse
    local bs = string.char(92)
    H.eq(parse("a   ").key, parse("a").key, "trailing blanks go")
    H.eq(
      parse("a" .. bs .. "    ").key,
      parse("a" .. bs .. " ").key,
      "but one stays behind a backslash"
    )
    H.ok(parse("a" .. bs .. " ").key ~= parse("a").key, "and it is part of the word")
    H.eq(parse("    ").empty, true)
    -- in one pass: 400 000 blanks took over 20 s when each of them copied the string
    local t0 = vim.uv.hrtime()
    local q = parse("a" .. (" "):rep(400000))
    local ms = (vim.uv.hrtime() - t0) / 1e6
    H.eq(q.key, parse("a").key)
    H.ok(ms < 3000, ("400 000 trailing blanks in %.0f ms"):format(ms))
  end
end
