-- TESTS/pick_core_session_spec.lua — lib.nvim.pick.core: a list being filtered, without a window
--
-- The session and the facade (`core.new`, `core.filter`, `core.matcher`): rows and their order, the positions of
-- a match, runs in slices on a clock the spec owns (so nothing depends on the speed of the host), a run that
-- is overtaken, a query that narrows the last one, items that stream in, rows beyond the top-K, fields, boost,
-- Unicode, empty and very long input, and 100 000 items.

return function(H)
  local core = require("lib.nvim.pick.core")
  local scheduler = require("lib.nvim.pick.core.scheduler")

  local function list(t)
    return vim.inspect(t, { newline = "", indent = "" })
  end

  --- On the clock below every look costs 1 ms, the scheduler's own looks too (start of the tick, start of the
  --- slice, end of the tick): a tick may take the budget and these.
  local SLACK = 3

  ---A scheduler on a clock of its own: every look at the clock costs 1 ms, deferred functions wait for `pump`.
  local function fake(budget_ms)
    local env = { t = 0, later = {}, looks = 0 }
    env.s = scheduler.new({
      budget_ms = budget_ms or 5,
      now = function()
        env.looks = env.looks + 1
        env.t = env.t + 1
        return env.t
      end,
      defer = function(fn)
        env.later[#env.later + 1] = fn
      end,
    })
    function env.pump()
      local run = env.later
      env.later = {}
      for _, fn in ipairs(run) do
        fn()
      end
      return #run
    end
    function env.finish(session)
      local rounds = 0
      while session:busy() do
        rounds = rounds + 1
        assert(rounds < 100000, "the run does not end")
        assert(env.pump() > 0, "busy, but nothing is planned")
      end
      return rounds
    end
    return env
  end

  ---Paths that look like a repository: the same list on every host.
  local function paths(n)
    local dirs =
      { "lua/lib/nvim", "lua/lib/lua", "TESTS", "docs/guides", "scripts/ci", "src/engine/native" }
    local names =
      { "init", "query", "matcher", "session", "readme", "picker", "view", "spec_helper" }
    local exts = { "lua", "md", "json", "rs" }
    local out = {}
    for i = 1, n do
      out[i] = ("%s/m%d/%s_%d.%s"):format(
        dirs[i % #dirs + 1],
        i % 97,
        names[i % #names + 1],
        i,
        exts[i % #exts + 1]
      )
    end
    return out
  end

  -- ── rows, order, count ───────────────────────────────────────────────────────────────────────────────────
  do
    local items =
      { "lua/pick/init.lua", "README.md", "lua/pick/core/init.lua", "init.lua", "docs/x.md" }
    local s = core.new({ scheme = "path" })
    s:set_items(items)
    -- nothing typed: every item, in its own order
    local rows, idx = s:rows()
    H.eq(list(rows), list(items))
    H.eq(list(idx), list({ 1, 2, 3, 4, 5 }))
    H.eq(list({ s:count() }), list({ 5, 5 }))
    H.eq(list((s:rows(2, 3))), list({ "README.md", "lua/pick/core/init.lua" }))
    H.eq(s:busy(), false)

    local q = s:set_query("init")
    H.eq(q.raw, "init")
    H.eq(rawequal(s:query(), q), true)
    rows, idx = s:rows()
    -- equal scores: the match closest behind the last separator, then the shorter path (fzf --scheme=path)
    H.eq(list(rows), list({ "init.lua", "lua/pick/init.lua", "lua/pick/core/init.lua" }))
    H.eq(list(idx), list({ 4, 1, 3 }))
    H.eq(list({ s:count() }), list({ 3, 5 }))
    H.eq(s:item(4), "init.lua")
    H.eq(s:item(99), nil)
    H.eq(list((s:rows(2, 2))), list({ "lua/pick/init.lua" }))
    H.eq(list((s:rows(3, 10))), list({ "lua/pick/core/init.lua" }))
    H.eq(list((s:rows(7, 9))), "{}")
    H.eq(list((s:rows(0, 1))), list({ "init.lua" }), "a row before the first is the first")

    s:set_query("zzz")
    H.eq(list((s:rows())), "{}")
    H.eq(list({ s:count() }), list({ 0, 5 }))
    s:set_query("!init")
    H.eq(
      list((s:rows())),
      list({ "README.md", "docs/x.md" }),
      "only inverse terms: the input order stays"
    )
    s:set_query("")
    H.eq(list((s:rows())), list(items), "back to everything")
    s:close()
    H.eq(list((s:rows())), "{}", "a closed session answers nothing")
    H.eq(list({ s:count() }), list({ 0, 0 }))
    s:close()
  end

  -- ── positions: byte ranges for the rows that are drawn ───────────────────────────────────────────────────
  do
    local s = core.new({
      scheme = "path",
      fields = {
        ext = function(item)
          return item:match("%.(%w+)$")
        end,
      },
    })
    s:set_items({ "docs/café.md", "lua/init.lua", "x" })
    s:set_query("cafe md")
    local _, idx = s:rows()
    H.eq(list(idx), list({ 1 }))
    -- `é` is two bytes: the ranges are bytes (0-based, end exclusive), ready for an extmark
    H.eq(list(s:positions(1)), list({ text = { { 5, 10 }, { 11, 13 } } }))
    H.eq(list(s:positions(2)), "{}", "an item that does not match has no positions")
    H.eq(list(s:positions(99)), "{}", "nor has one that does not exist")
    s:set_query("'init ext:lua")
    H.eq(list(s:positions(2)), list({ ext = { { 0, 3 } }, text = { { 4, 8 } } }))
    s:set_query("ii")
    H.eq(
      list(s:positions(2)),
      list({ text = { { 4, 5 }, { 6, 7 } } }),
      "a fuzzy match: each character"
    )
    s:set_query("lua | xyz !zzz ^lua")
    H.eq(
      list(s:positions(2)),
      list({ text = { { 0, 3 } } }),
      "ranges that overlap are merged; `!` marks nothing"
    )
    s:set_query("")
    H.eq(list(s:positions(2)), "{}")
    s:close()
  end

  -- ── on_update and generations ────────────────────────────────────────────────────────────────────────────
  do
    local seen = {}
    local s
    s = core.new({
      on_update = function(info)
        seen[#seen + 1] = ("%s %d/%d g%d"):format(
          info.done and "done" or "busy",
          info.matched,
          info.total,
          info.generation
        )
      end,
    })
    s:set_items({ "ab", "ba", "abc" })
    s:set_query("ab")
    s:set_query(" ab ") -- the same search: no run, no call
    s:set_query("abc")
    H.eq(list(seen), list({ "done 3/3 g1", "done 2/3 g2", "done 1/3 g3" }))
    s:close()
    s:set_query("a")
    H.eq(#seen, 3, "a closed session calls no more")
  end

  -- ── a long list: the first slice inside the call, the rest in slices ─────────────────────────────────────
  do
    local items = paths(20000)
    local want = core.filter(items, "init lua", { scheme = "path", limit = 50 })
    H.ok(#want == 50, "the reference has rows")

    local env = fake(5)
    local updates = 0
    local s = core.new({
      scheme = "path",
      limit = 50,
      scheduler = env.s,
      on_update = function()
        updates = updates + 1
      end,
    })
    s:set_query("init lua")
    s:set_items(items)
    H.eq(s:busy(), true, "20 000 items do not fit into one slice of this clock")
    local matched, total = s:count()
    H.ok(matched > 0 and matched < 2500, "but the first slice ran inside the call: " .. matched)
    H.eq(total, 20000)
    H.ok(#(s:rows()) > 0, "and rows are there to draw")
    local before = env.t
    env.pump()
    H.ok(env.t - before <= 5 + SLACK, ("a slice keeps to the budget: %d ms"):format(env.t - before))
    local rounds = env.finish(s)
    H.ok(rounds > 3, "the run took several slices: " .. rounds)
    H.ok(
      env.s.stats.max_ms <= 5 + SLACK,
      ("no tick over the budget: %d ms"):format(env.s.stats.max_ms)
    )
    H.eq(list((s:rows())), list(want), "the rows are those of a run in one go")
    H.ok(
      updates >= 2 and updates <= rounds + 3,
      "one call per slice that changed something: " .. updates
    )
    H.eq(#env.later, 0, "nothing is planned once the run is over")

    -- a run that is overtaken stops: the old query costs no more slices
    s:set_query("zq")
    H.eq(s:busy(), true)
    local q = s:set_query("readme md")
    local looks = env.looks
    env.finish(s)
    H.eq(s:query(), q)
    H.eq(list((s:rows())), list((core.filter(items, "readme md", { scheme = "path", limit = 50 }))))
    local one_run = env.looks - looks
    s:set_query("x1")
    s:set_query("x2")
    s:set_query("x3")
    s:set_query("matcher json")
    looks = env.looks
    env.finish(s)
    H.ok(
      env.looks - looks < one_run * 2,
      ("three overtaken runs cost next to nothing: %d looks against %d"):format(
        env.looks - looks,
        one_run
      )
    )
    H.eq(
      list((s:rows())),
      list((core.filter(items, "matcher json", { scheme = "path", limit = 50 })))
    )

    -- close in the middle of a run
    s:set_query("view")
    H.eq(s:busy(), true)
    s:close()
    H.eq(s:busy(), false)
    env.pump()
    H.eq(#env.later, 0, "a closed session plans nothing")
    H.eq(env.s:idle(), true)
  end

  -- ── the clock is asked in proportion to the work: a long fuzzy word costs text times word ────────────────
  do
    local items = {}
    for i = 1, 3000 do
      items[i] = "abcdefghijklmnopqrstuvwxyz0123456789"
    end
    local function looks(text)
      local env = fake(5)
      local s = core.new({ scheduler = env.s })
      s:set_query(text)
      s:set_items(items)
      env.finish(s)
      H.eq((s:count()), 3000)
      s:close()
      return env.looks
    end
    local short, long = looks("a"), looks("abcdefghijklmnopqrstuvwxyz")
    -- with the clock asked per text only, a slice of this query ran several times its budget
    H.ok(
      long > short * 5,
      ("26 characters ask the clock more often than one: %d against %d"):format(long, short)
    )
    H.ok(
      looks("'abcdefghijklmnopqrstuvwxyz") < short * 2,
      "one piece is found in one pass: no more than a short word"
    )
  end

  -- ── a query that narrows the last one looks only at what that one found ──────────────────────────────────
  do
    local items = paths(20000)
    local env = fake(5)
    local s = core.new({ scheme = "path", limit = 40, scheduler = env.s })
    s:set_items(items)
    -- count the texts a run looks at: every matcher shares one `match`
    local class = getmetatable(core.matcher("a")).__index
    local real_match, matched_texts = class.match, 0
    class.match = function(...)
      matched_texts = matched_texts + 1
      return real_match(...)
    end
    ---@return integer texts How many texts the run looked at.
    local function run(text)
      local before = matched_texts
      s:set_query(text)
      env.finish(s)
      return matched_texts - before
    end
    local function same(text)
      H.eq(
        list((s:rows())),
        list((core.filter(items, text, { scheme = "path", limit = 40 }))),
        ("rows for %q"):format(text)
      )
      local matched = s:count()
      local _, all = core.filter(items, text, { scheme = "path" })
      H.eq(matched, #all, ("count for %q"):format(text))
    end
    local full = run("sessi")
    H.eq(full, 20000, "a first query looks at every item")
    same("sessi")
    local chain = {
      "sessio",
      "session",
      "session lua",
      "session 'lua",
      "session 'lua !m5",
      "session 'lua !m5 _1",
    }
    for _, text in ipairs(chain) do
      local cost = run(text)
      local found = s:count()
      same(text)
      H.ok(
        cost * 3 < full,
        ("%q looked at less than a third of the list: %d against %d"):format(text, cost, full)
      )
      H.ok(cost >= found, "and at least at what it found")
    end
    -- a query that does not narrow starts over, and is right
    for _, text in ipairs({ "sess", "ses | view", "view", "vie", "!view", "", "V", "v" }) do
      run(text)
      same(text)
    end

    -- narrowing a run that had not finished: its matches so far, and everything it had not reached
    s:set_query("ma")
    H.eq(s:busy(), true)
    s:set_query("mat")
    H.eq(s:busy(), true)
    s:set_query("matc")
    env.finish(s)
    same("matc")
    -- and the same with items arriving in between
    local s2 = core.new({ scheme = "path", limit = 40, scheduler = env.s })
    s2:set_query("pi")
    s2:append(vim.list_slice(items, 1, 9000))
    s2:set_query("pic")
    s2:append(vim.list_slice(items, 9001, 20000))
    s2:set_query("pick")
    env.finish(s2)
    H.eq(list((s2:rows())), list((core.filter(items, "pick", { scheme = "path", limit = 40 }))))
    s:close()
    s2:close()
    class.match = real_match
  end

  -- ── items that stream in ─────────────────────────────────────────────────────────────────────────────────
  do
    local items = paths(3000)
    local want = core.filter(items, "spec", { limit = 30 })
    local s = core.new({ limit = 30 })
    s:set_query("spec")
    local mine = vim.list_slice(items, 1, 100)
    s:set_items(mine)
    for from = 101, 3000, 700 do
      s:append(vim.list_slice(items, from, math.min(from + 699, 3000)))
    end
    s:append({})
    H.eq(s:sync(), true)
    H.eq(#mine, 100, "the table that was handed in is not appended to")
    H.eq(list((s:rows())), list(want))
    H.eq(list({ s:count() }), list({ #select(2, core.filter(items, "spec")), 3000 }))
    -- append to a run that is over: it resumes, the indices go on
    s:append({ "zz/spec.lua" })
    s:sync()
    local _, idx = s:rows()
    H.eq(s:item(3001), "zz/spec.lua")
    H.ok(vim.tbl_contains(idx, 3001), "the new item is ranked")
    -- with nothing typed, appended items are rows at once
    local s2 = core.new()
    s2:append({ "a", "b" })
    s2:append({ "c" })
    H.eq(list((s2:rows())), list({ "a", "b", "c" }))
    H.eq(list({ s2:count() }), list({ 3, 3 }))
    -- set_items replaces
    s2:set_items({ "x" })
    H.eq(list((s2:rows())), list({ "x" }))
    s:close()
    s2:close()
  end

  -- ── rows beyond the top-K ────────────────────────────────────────────────────────────────────────────────
  do
    local items = paths(4000)
    local all = core.filter(items, "lua")
    H.ok(#all > 900, "enough matches")
    local s = core.new({ limit = 20 })
    s:set_items(items)
    s:set_query("lua")
    s:sync()
    H.eq(#(s:rows()), 20, "the default answer is the top-K")
    H.eq(list((s:rows())), list(vim.list_slice(all, 1, 20)))
    local first = s:rows(1, 100)
    H.eq(#first, 20, "further rows are not in order yet: what is known is answered")
    H.eq(s:busy(), true, "and the rest is being ordered")
    H.eq(s:sync(), true)
    H.eq(list((s:rows(1, 100))), list(vim.list_slice(all, 1, 100)))
    H.eq(list((s:rows(90, 95))), list(vim.list_slice(all, 90, 95)))
    -- to the very end, in steps like a list being scrolled
    for to = 150, #all + 200, 333 do
      s:rows(1, to)
      s:sync()
    end
    s:rows(1, #all + 50)
    s:sync()
    H.eq(list((s:rows(1, #all + 50))), list(all), "every match, in order")
    H.eq(s:busy(), false, "asking beyond the last match orders nothing more")
    -- on a clock: ordering more rows is sliced too, and says when it is done
    local env = fake(5)
    local done_seen = {}
    local s2 = core.new({
      limit = 10,
      scheduler = env.s,
      on_update = function(info)
        done_seen[#done_seen + 1] = info.done
      end,
    })
    s2:set_items(items)
    s2:set_query("lua")
    env.finish(s2)
    done_seen = {}
    s2:rows(1, 800)
    H.eq(s2:busy(), true)
    env.finish(s2)
    H.eq(done_seen[#done_seen], true, "on_update says when the rows are there")
    H.eq(list((s2:rows(1, 800))), list(vim.list_slice(all, 1, 800)))
    H.ok(env.s.stats.max_ms <= 5 + SLACK, "within the budget")
    s:close()
    s2:close()
  end

  -- ── items that are tables, fields, boost ─────────────────────────────────────────────────────────────────
  do
    local items = {
      { text = "alpha", kind = "fn", uses = 1 },
      { text = "alphabet", kind = "var", uses = 50 },
      { text = "beta", kind = "fn", uses = 9 },
      { text = "Alpha", kind = "Class" },
    }
    local opts = {
      fields = {
        kind = function(item)
          return item.kind
        end,
        none = function()
          return nil
        end,
      },
    }
    local function texts(query, o)
      local out = {}
      for i, item in ipairs((core.filter(items, query, o or opts))) do
        out[i] = item.text
      end
      return table.concat(out, " ")
    end
    H.eq(texts("alpha"), "alpha Alpha alphabet", "`item.text` is what is matched")
    H.eq(texts("kind:fn"), "beta alpha", "equal scores: the shorter text first")
    H.eq(texts("kind:fn alpha"), "alpha")
    H.eq(texts("kind:!fn"), "alphabet Alpha")
    H.eq(texts("!kind:fn a"), "Alpha alphabet")
    H.eq(texts("kind:C"), "Alpha", "smart case in a field")
    H.eq(texts("kind:var | kind:Class"), "Alpha alphabet")
    H.eq(texts("none:x"), "", "a field an item does not have matches nothing")
    H.eq(texts("none:!x"), "alpha alphabet beta Alpha", "and its inverse everything")
    H.eq(texts("kind:fn", {}), "", "without the field the word is text")
    -- another text
    local by_kind = {
      text = function(item)
        return item.kind
      end,
    }
    H.eq(texts("fn", by_kind), "alpha beta")
    -- a text function that answers no string
    H.eq(
      texts("5", {
        text = function(item)
          return item.uses
        end,
      }),
      "alphabet"
    )
    -- boost: added to the score of what matches; alone it ranks when nothing is typed
    local boosted = {
      boost = function(item)
        return item.uses
      end,
    }
    H.eq(texts("alpha", boosted), "alphabet alpha Alpha")
    H.eq(texts("", boosted), "alphabet beta alpha Alpha")
    H.eq(texts("zz", boosted), "")
    -- items that are neither strings nor tables with a text
    local odd = core.filter({ 12, true, 3.5, 120 }, "12")
    H.eq(list(odd), list({ 12, 120 }))
  end

  -- ── case, marks, exact mode ──────────────────────────────────────────────────────────────────────────────
  do
    local items = { "Résumé.md", "resume.md", "RESUME.MD" }
    local function f(query, o)
      return table.concat((core.filter(items, query, o)), " ")
    end
    H.eq(f("resume"), "Résumé.md resume.md RESUME.MD")
    H.eq(f("Resume"), "Résumé.md", "an upper-case letter minds the case, the marks stay ignored")
    H.eq(f("RESUME"), "RESUME.MD")
    H.eq(f("rESUME"), "")
    H.eq(f("résumé"), "Résumé.md", "typed with the mark: only with the mark")
    H.eq(f("resume", { normalize = false }), "resume.md RESUME.MD")
    H.eq(f("resume", { case = "respect" }), "resume.md")
    H.eq(f("RESUME", { case = "ignore" }), "Résumé.md resume.md RESUME.MD")
    H.eq(f("rsm", { fuzzy = false }), "")
    H.eq(f("'rsm", { fuzzy = false }), "Résumé.md resume.md RESUME.MD")
  end

  -- ── Unicode, bytes that are no UTF-8, empty and very long texts ──────────────────────────────────────────
  do
    local long = ("x"):rep(70000) .. "needle" .. ("y"):rep(70000)
    local items = {
      "",
      " ",
      "日本語のテキスト",
      "Привет мир",
      "ΑΒΓ αβγ",
      "a\255b\254c",
      "\255\255",
      "emoji 😀 smile",
      long,
      "e\204\129", -- e + combining acute
      "a\0b",
      "\t\n",
    }
    local function f(query)
      -- the whole text of every item: one of them is far beyond the default `max_text_len`
      local _, idx = core.filter(items, query, { max_text_len = 0 })
      return list(idx)
    end
    H.eq(f("本テ"), list({ 3 }))
    H.eq(f("привет"), list({ 4 }), "lower case beyond ASCII")
    H.eq(f("МИР"), "{}", "smart case beyond ASCII")
    H.eq(f("αβγ"), list({ 5 }))
    H.eq(f("'γ α"), list({ 5 }), "ΑΒΓ folds to αβγ")
    H.eq(f("abc"), list({ 6 }), "bytes that are no UTF-8 are skipped over like any character")
    H.eq(f("\255"), list({ 7, 6 }))
    H.eq(f("😀"), list({ 8 }))
    H.eq(f("needle"), list({ 9 }), "a text of 140 000 characters")
    H.eq(f("xneedley"), list({ 9 }))
    H.eq(f("^x y$"), list({ 9 }))
    H.eq(f("'ab"), "{}")
    H.eq(f("a\0b"), list({ 11 }), "a NUL is a character")
    H.eq(
      f("^$"),
      list({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 }),
      "no term: everything, the empty text too"
    )
    H.eq(f("!e"), list({ 1, 2, 3, 4, 5, 6, 7, 11, 12 }))
    H.eq(f("é"), "{}", "a composed letter is not a letter followed by a combining mark")
    H.eq(f("e"), list({ 10, 8, 9 }))
    -- positions in a text with bytes that are no UTF-8, and at the end of the long one
    local m = core.matcher("bc")
    H.eq(list(m:positions("a\255b\254c")), list({ text = { { 2, 3 }, { 4, 5 } } }))
    m = core.matcher("'needle")
    H.eq(list(m:positions(long)), list({ text = { { 70000, 70006 } } }))
    m = core.matcher("本テ")
    H.eq(list(m:positions("日本語のテキスト")), list({ text = { { 3, 6 }, { 12, 15 } } }))
    -- a query as long as a text, and longer than any
    local whole = { max_text_len = 0 }
    H.eq(#(core.filter({ ("ab"):rep(5000) }, ("ab"):rep(5000), whole)), 1)
    H.eq(#(core.filter({ ("ab"):rep(5000) }, ("ab"):rep(5001), whole)), 0)
    H.eq(#(core.filter({ ("ab"):rep(5000) }, ("b"):rep(5000), whole)), 1)
    H.eq(#(core.filter({ ("ab"):rep(5000) }, ("b"):rep(5001), whole)), 0)
    -- nothing to filter
    H.eq(list({ core.filter({}, "a") }), "{ {}, {}, true }")
    H.eq(list({ core.filter({}, "") }), "{ {}, {}, true }")
  end

  -- ── the matcher alone ────────────────────────────────────────────────────────────────────────────────────
  do
    local m = core.matcher("'pick lua$", { scheme = "path" })
    local score, tie = m:match("lua/pick/init.lua")
    H.ok(score and score > 0 and tie and tie > 0)
    H.eq(m:match("lua/pick/init.md"), nil)
    H.eq(m:match(""), nil)
    -- a parsed query is taken as it is
    local q = core.parse("^lua", {})
    H.eq(q.sets[1][1].typ, "prefix")
    m = core.matcher(q)
    H.ok(m:match("lua/x"))
    H.eq(m:match("x/lua"), nil)
    -- fields by name
    m = core.matcher("ext:lua", {
      fields = {
        ext = function(item)
          return item.ext
        end,
      },
    })
    H.ok(m:match("whatever", { ext = "lua" }))
    H.eq(m:match("whatever", { ext = "md" }), nil)
    H.eq(m:match("lua", {}), nil)
    -- the score does not depend on whether the caller says the text is plain ASCII
    m = core.matcher("init")
    H.eq(m:match("lua/init.lua", nil, false), (m:match("lua/init.lua")))
    -- a term of one character, asked without positions, reports none (it once reported one that was never
    -- written: the first such match in a fresh editor then failed on an empty scratch entry)
    local algo = require("lib.nvim.pick.core.algo")
    local scheme = require("lib.nvim.pick.core.fold").scheme("default")
    local sc, from, to, npos = algo.match("xxa", false, core.parse("a").sets[1][1], scheme, false)
    H.eq(list({ sc, from, to, npos }), list({ 16, 3, 4, 0 }))
    sc, from, to, npos = algo.match("xxa", false, core.parse("a").sets[1][1], scheme, true)
    H.eq(list({ sc, from, to, npos, algo.pos[1] }), list({ 16, 3, 4, 1, 3 }))
    local ok, err = pcall(core.matcher, "a", { scheme = "nope" })
    H.eq(ok, false)
    H.ok(tostring(err):find("scheme", 1, true), tostring(err))
  end

  -- ── wrong arguments, and callbacks that raise ────────────────────────────────────────────────────────────
  do
    local function refused(what, fn, ...)
      local ok, err = pcall(fn, ...)
      H.eq(ok, false, what .. " is refused")
      H.ok(tostring(err):find("lib.nvim.pick.core", 1, true), tostring(err))
    end
    refused("new(7)", core.new, 7)
    refused("a text that is no function", core.new, { text = "name" })
    refused("an on_update that is no function", core.new, { on_update = true })
    refused("a boost that is no function", core.new, { boost = 1 })
    refused("limit 0", core.new, { limit = 0 })
    refused("fields that are no table", core.new, { fields = "ext" })
    refused("filter without a list", core.filter, nil, "a")
    refused("filter without a query", core.filter, {}, nil)
    refused("parse(nil)", core.parse, nil)
    local s = core.new()
    refused("set_items(nil)", s.set_items, s, nil)
    refused("append('x')", s.append, s, "x")
    refused("set_query(nil)", s.set_query, s, nil)
    s:close()

    -- a callback of the caller that raises ends the run: reported once, and the session is not busy for ever
    local errors = {}
    local later = {}
    local sched = scheduler.new({
      defer = function(fn)
        later[#later + 1] = fn
      end,
      on_error = function(err)
        errors[#errors + 1] = err
      end,
    })
    local calls = 0
    local s2 = core.new({
      scheduler = sched,
      on_update = function()
        calls = calls + 1
        error("the window is gone")
      end,
    })
    s2:set_items({ "a", "b" })
    H.eq(#errors, 1, "the error is reported")
    H.eq(calls, 1)
    s2:set_query("a")
    H.eq(#errors, 2, "and so is the next one: nothing is swallowed")
    H.ok(errors[1]:find("the window is gone", 1, true), errors[1])
    H.eq(s2:busy(), false, "the run is over")
    H.eq(s2:sync(100), true)
    H.eq(list((s2:rows())), list({ "a" }), "what was found stays")
    local s3 = core.new({
      scheduler = sched,
      text = function(item)
        if item == 3 then
          error("no text")
        end
        return tostring(item)
      end,
    })
    s3:set_query("1")
    s3:set_items({ 1, 2, 3, 4 })
    H.eq(#errors, 3)
    H.eq(s3:busy(), false)
    -- the next change starts a run as usual
    s3:set_items({ 1, 12 })
    H.eq(list((s3:rows())), list({ 1, 12 }))
    H.eq(#errors, 3)
    -- a `text` that raises in the middle of a slice: that run has no result, and what comes next starts from
    -- scratch (the rows the slice had found must not show up twice)
    local raised = false
    local s4 = core.new({
      scheduler = sched,
      text = function(item)
        if item == "b3" and not raised then
          raised = true
          error("once")
        end
        return item
      end,
    })
    s4:set_query("b")
    s4:set_items({ "b1", "b2", "b3", "b4" })
    H.eq(#errors, 4)
    H.eq(s4:busy(), false)
    H.eq(list((s4:rows())), list({}), "a run that failed has no rows")
    H.eq(select(1, s4:count()), 0)
    s4:append({ "b5" })
    H.eq(s4:sync(100), true)
    H.eq(list((s4:rows())), list({ "b1", "b2", "b3", "b4", "b5" }), "every row once")
    H.eq(select(1, s4:count()), 5)
    H.eq(#errors, 4)
    s2:close()
    s3:close()
    s4:close()

    -- a byte that can start no UTF-8 sequence (0xF5 and up) is a character of its own, as are its followers
    local units = {}
    H.eq(require("lib.nvim.pick.core.fold").codepoints("a\245\128\128b", units), 5)
    H.eq(require("lib.nvim.pick.core.fold").codepoints("a\244\128\128\128b", units), 3)
  end

  -- ── what a caller is told: filter, options, an on_update that raises ─────────────────────────────────────
  do
    -- filter: a `text` that raises is raised to the caller, not answered with an empty list
    local ok, err = pcall(core.filter, { "a", "b" }, "a", {
      text = function()
        error("no text here")
      end,
    })
    H.eq(ok, false, "filter raises what a callback raised")
    H.ok(tostring(err):find("no text here", 1, true), tostring(err))
    H.ok(tostring(err):find("lib.nvim.pick.core: filter", 1, true), tostring(err))

    -- filter runs to the end unless it is given a time; then it says whether the answer is the whole one
    local function slow(item)
      local till = vim.uv.hrtime() + 2e6
      while vim.uv.hrtime() < till do
      end
      return item
    end
    local many = {}
    for i = 1, 60 do
      many[i] = "x" .. i
    end
    local part, _, complete = core.filter(many, "x", { text = slow, timeout_ms = 20 })
    H.eq(complete, false, "out of time: the answer is marked as a part")
    H.ok(#part < 60, "and it is one: " .. #part)
    local whole, _, all_done = core.filter(many, "x", { text = slow })
    H.eq(all_done, true)
    H.eq(#whole, 60, "without a time it runs to the end")
    local okt = pcall(core.filter, many, "x", { timeout_ms = "soon" })
    H.eq(okt, false, "a timeout that is no number is refused")

    -- a text that is nil is an empty text, not the word "nil"
    local function none()
      return nil
    end
    H.eq(#core.filter({ 1, 2 }, "", { text = none }), 2)
    H.eq(#core.filter({ 1, 2 }, "nil", { text = none }), 0, "nil is not searched as a word")

    -- options: a misspelt one, a field called `text`, a length that is none
    local function refused(what, opts, needle)
      local ok2, err2 = pcall(core.new, opts)
      H.eq(ok2, false, what .. " is refused")
      H.ok(tostring(err2):find(needle, 1, true), tostring(err2))
    end
    refused("an unknown option", { limt = 3 }, "unknown option")
    refused("a field called text", { fields = { text = tostring } }, "'text'")
    refused("a negative max_text_len", { max_text_len = -1 }, "max_text_len")
    local okf, errf = pcall(core.filter, { "a" }, "a", { limt = 3 })
    H.eq(okf, false, "filter refuses an unknown option too")
    H.ok(tostring(errf):find("unknown option", 1, true), tostring(errf))

    -- only the first `max_text_len` bytes of a text are searched (default 4096), cut between characters
    local long = ("a"):rep(5000) .. "needle"
    H.eq(#core.filter({ long }, "needle"), 0, "beyond the default limit")
    H.eq(#core.filter({ long }, "needle", { max_text_len = 0 }), 1, "0: no limit")
    H.eq(#core.filter({ long }, "needle", { max_text_len = 6000 }), 1)
    local sm = core.new({ max_text_len = 4 })
    sm:set_items({ "äöü" }) -- 6 bytes: the cut at 4 falls between ö and ü
    sm:set_query("ö")
    H.eq(sm:sync(1000), true)
    local _, mi = sm:rows()
    H.eq(list(sm:positions(mi[1]).text), list({ { 2, 4 } }), "the second character is whole")
    sm:set_query("ü")
    H.eq(sm:sync(1000), true)
    H.eq(select(1, sm:count()), 0, "the third is beyond the limit")
    sm:close()

    -- an on_update that raises in the middle of a run: reported once, and the run goes on to its end
    local env = fake(5)
    local errors = {}
    env.s.on_error = function(e)
      errors[#errors + 1] = e
    end
    local calls = 0
    local su = core.new({
      scheduler = env.s,
      on_update = function()
        calls = calls + 1
        error("cannot draw")
      end,
    })
    su:set_query("a")
    local before_run = #errors
    calls = 0
    su:set_items(paths(4000))
    H.eq(su:busy(), true, "more than one slice")
    env.finish(su)
    H.ok(calls > 2, "on_update was called in every slice: " .. calls)
    H.eq(#errors - before_run, 1, "reported once for the run")
    local _, every = core.filter(paths(4000), "a")
    H.eq(select(1, su:count()), #every, "and the run found everything")
    su:close()
  end

  -- ── callbacks that reach back into the session ───────────────────────────────────────────────────────────
  do
    -- a `text` that lets the event loop run (it must not, but it happens: vim.wait, a blocking call) starts
    -- the next tick inside the slice. That tick must leave the slice alone: every row once.
    local env = fake(5)
    local nested = 0
    local s = core.new({
      scheduler = env.s,
      limit = 5000,
      text = function(item)
        if item == 3 or item % 400 == 0 then -- 3: inside the slice that runs in set_items
          nested = nested + 1
          env.s:tick()
        end
        return "x" .. item
      end,
    })
    local items = {}
    for i = 1, 2000 do
      items[i] = i
    end
    s:set_query("x")
    s:set_items(items)
    env.finish(s)
    H.ok(nested >= 5, "the tick was entered from inside: " .. nested)
    H.eq(select(1, s:count()), 2000, "every item counted once")
    local rows = s:rows(1, 5000)
    local seen, twice = {}, 0
    for _, item in ipairs(rows) do
      if seen[item] then
        twice = twice + 1
      end
      seen[item] = true
    end
    H.eq(#rows, 2000)
    H.eq(twice, 0, "no row twice")
    H.eq(s:sync(100), true)
    s:close()

    -- sync from a callback of the run cannot finish that run: it says so instead of spinning
    local inner
    local s0
    s0 = core.new({
      scheduler = fake(5).s,
      text = function(item)
        if item == "a2" then
          inner = s0:sync(50)
        end
        return item
      end,
    })
    s0:set_query("a")
    s0:set_items({ "a1", "a2", "a3" })
    H.eq(inner, false, "sync inside a slice answers false")
    H.eq(select(1, s0:count()), 3)
    s0:close()

    -- append from a `text`: the item is not lost (the caller's table is not the session's)
    local env2 = fake(5)
    local s1
    local added = false
    s1 = core.new({
      scheduler = env2.s,
      text = function(item)
        if item == "a1" and not added then
          added = true
          s1:append({ "a9" })
        end
        return item
      end,
    })
    s1:set_query("a")
    local mine = { "a1", "a2" }
    s1:set_items(mine)
    env2.finish(s1)
    H.eq(list((s1:rows())), list({ "a1", "a2", "a9" }), "the appended item is a row")
    H.eq(list({ s1:count() }), list({ 3, 3 }))
    H.eq(#mine, 2, "the caller's table is untouched")
    s1:close()

    -- set_query from a `text`: the run it overtakes writes nothing back
    local env3 = fake(5)
    local s2
    local switched = false
    s2 = core.new({
      scheduler = env3.s,
      text = function(item)
        if item == "ab2" and not switched then
          switched = true
          s2:set_query("ab")
        end
        return item
      end,
    })
    s2:set_query("a")
    s2:set_items({ "a1", "ab2", "a3", "ab4" })
    env3.finish(s2)
    H.eq(list((s2:rows())), list({ "ab2", "ab4" }), "the rows of the new query")
    H.eq(list({ s2:count() }), list({ 2, 4 }), "and its count")
    s2:close()

    -- set_items and close from a `text`
    local env4 = fake(5)
    local s3
    local replaced = false
    s3 = core.new({
      scheduler = env4.s,
      text = function(item)
        if item == "a1" and not replaced then
          replaced = true
          s3:set_items({ "a7", "b8" })
        end
        return item
      end,
    })
    s3:set_query("a")
    s3:set_items({ "a1", "a2", "a3" })
    env4.finish(s3)
    H.eq(list((s3:rows())), list({ "a7" }), "the rows of the new items")
    H.eq(list({ s3:count() }), list({ 1, 2 }))
    s3:close()
    local s4
    s4 = core.new({
      scheduler = env4.s,
      text = function(item)
        s4:close()
        return item
      end,
    })
    s4:set_query("a")
    s4:set_items({ "a1", "a2" })
    H.eq(s4:busy(), false)
    H.eq(list({ s4:count() }), list({ 0, 0 }), "closed from its own callback")

    -- a closed session takes nothing more: a finder that still delivers fills nothing and starts no run
    local env5 = fake(5)
    local s5 = core.new({ scheduler = env5.s })
    s5:set_query("a")
    s5:set_items({ "a1" })
    s5:close()
    env5.pump()
    s5:append({ "a2", "a3" })
    s5:set_items({ "a4" })
    H.eq(s5:set_query("b"), s5:query(), "set_query answers the query it has")
    H.eq(s5:busy(), false, "a closed session is never busy")
    H.eq(list({ s5:count() }), list({ 0, 0 }), "and holds no items")
    env5.pump()
    H.eq(env5.s:idle(), true, "nothing is planned for it")

    -- a NUL in the query (a paste, a binary name) is a character like any other
    local zero = string.char(0)
    local fold = require("lib.nvim.pick.core.fold")
    H.eq(fold.lower("É" .. zero .. "Ä"), "é" .. zero .. "ä")
    local s6 = core.new()
    s6:set_items({ "é" .. zero .. "x", "plain" })
    local okq, errq = pcall(s6.set_query, s6, "é" .. zero)
    H.eq(okq, true, "set_query with a NUL: " .. tostring(errq))
    H.eq(s6:sync(1000), true)
    H.eq(select(1, s6:count()), 1)
    s6:close()

    -- the scratch of the matcher is given back after a very long text
    local m = core.matcher("x")
    m:match("x")
    collectgarbage()
    collectgarbage()
    local before = collectgarbage("count")
    do
      local huge = ("é"):rep(1024 * 1024)
      m:match(huge)
    end
    m:match("x")
    collectgarbage()
    collectgarbage()
    local kept = collectgarbage("count") - before
    H.ok(kept < 4096, ("%.0f KB kept after a 2 MB text"):format(kept))
  end

  -- ── 100 000 items ────────────────────────────────────────────────────────────────────────────────────────
  do
    local items = paths(100000)
    local env = fake(6)
    local s = core.new({ scheme = "path", scheduler = env.s })
    s:set_items(items)
    local worst = 0
    -- typed one key after the other, each before the run for the last one is over
    for _, text in ipairs({ "i", "in", "ini", "init", "init ", "init l", "init lu", "init lua" }) do
      local before = env.t
      s:set_query(text)
      worst = math.max(worst, env.t - before)
      for _ = 1, 3 do
        before = env.t
        env.pump()
        worst = math.max(worst, env.t - before)
      end
    end
    env.finish(s)
    H.ok(
      worst <= 6 + SLACK,
      ("no key and no tick held the editor longer than the budget: %d ms"):format(worst)
    )
    H.ok(env.s.stats.max_ms <= 6 + SLACK, ("stats agree: %d ms"):format(env.s.stats.max_ms))
    local rows, idx = s:rows()
    H.eq(#rows, 300, "the default top-K")
    local want, want_idx = core.filter(items, "init lua", { scheme = "path", limit = 300 })
    H.eq(list(idx), list(want_idx), "the same rows as a run in one go")
    H.eq(rows[1], want[1])
    local matched, total = s:count()
    H.eq(total, 100000)
    local _, every = core.filter(items, "init lua", { scheme = "path" })
    H.eq(matched, #every, "and the same number of matches")
    H.ok(matched > 6000, "of which there are many: " .. matched)
    s:close()

    -- real time, generously: the whole list in one go is far below a second on any host this runs on, and the
    -- bound only catches a matcher that went quadratic (the measured numbers are in the module's README)
    local t0 = vim.uv.hrtime()
    local _, all = core.filter(items, "init lua", { scheme = "path", limit = 300 })
    local ms = (vim.uv.hrtime() - t0) / 1e6
    H.eq(#all, 300)
    H.ok(ms < 20000, ("100 000 items in %.0f ms"):format(ms))
  end
end
