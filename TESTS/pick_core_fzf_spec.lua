-- TESTS/pick_core_fzf_spec.lua — lib.nvim.pick.core against what the real fzf answers
--
-- TESTS/fixtures/pick_core_fzf.json holds, for a fixed list and a fixed set of queries, the lines fzf v0.73.1
-- prints and their order (written by scripts/gen-pick-core-fzf-fixture.lua from the program itself). This spec
-- holds the core against it, so it needs no fzf: which items match (the whole query syntax: fuzzy, `'exact`,
-- `'word'`, `^prefix`, `suffix$`, `^equal$`, `!inverse`, `a | b`, `\ `, smart case, the letters fzf folds) and
-- in which order (the scores, and what breaks a tie).
--
--   index    `fzf -f q --tiebreak=index`   the score alone orders, then the input order
--   default  `fzf -f q`                    score, then the shorter line
--   path     `fzf -f q --scheme=path`      path scores, the match closest behind the last separator, the length

return function(H)
  local core = require("lib.nvim.pick.core")

  local here = vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2)))
  local f = assert(io.open(here .. "/fixtures/pick_core_fzf.json", "rb"))
  local fixture = vim.json.decode(f:read("*a"))
  f:close()
  local items = fixture.items
  H.ok(#items > 100 and #fixture.cases > 200, "the fixture is the generated one")
  H.ok(
    fixture.fzf:find("^0%.73%.1"),
    "the fixture comes from fzf 0.73.1 (the port names that version)"
  )

  ---The first difference between two index lists, as text; nil if they are equal.
  local function diff(got, want)
    for i = 1, math.max(#got, #want) do
      if got[i] ~= want[i] then
        return ("row %d: got %s, fzf has %s (%d rows against %d)"):format(
          i,
          got[i] and vim.inspect(items[got[i]]) or "nothing",
          want[i] and vim.inspect(items[want[i]]) or "nothing",
          #got,
          #want
        )
      end
    end
    return nil
  end

  local failures = {}
  local function check(mode, case, got)
    local d = diff(got, case[mode])
    if d then
      failures[#failures + 1] = ("%-7s %s: %s"):format(mode, vim.inspect(case.query), d)
    end
  end

  for _, case in ipairs(fixture.cases) do
    -- score alone: the matcher, sorted here (stable by index)
    local m = core.matcher(case.query, { scheme = "default" })
    local scored = {}
    for i, item in ipairs(items) do
      local score = m:match(item)
      if score then
        scored[#scored + 1] = { i, score }
      end
    end
    table.sort(scored, function(a, b)
      if a[2] ~= b[2] then
        return a[2] > b[2]
      end
      return a[1] < b[1]
    end)
    local got = {}
    for k, pair in ipairs(scored) do
      got[k] = pair[1]
    end
    check("index", case, got)

    -- the whole way through a session: scores, tie-break, top-K
    local _, idx = core.filter(items, case.query, { scheme = "default" })
    check("default", case, idx)
    _, idx = core.filter(items, case.query, { scheme = "path" })
    check("path", case, idx)
  end

  if #failures > 0 then
    error(
      ("FAIL %d of %d comparisons with fzf differ:\n  %s"):format(
        #failures,
        #fixture.cases * 3,
        table.concat(failures, "\n  ", 1, math.min(#failures, 25))
      )
    )
  end
end
