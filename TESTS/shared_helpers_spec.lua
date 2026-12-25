-- TESTS/shared_helpers_spec.lua -- async.shared, tables.sorted_keys, notify's once
--
-- `done` callbacks are kept and called from the spec body, so no case depends on
-- a timer; the only waits are for the scheduled error reports.

return function(H)
  local async = require("lib.nvim.async")
  local tables = require("lib.lua.tables")
  local notify = require("lib.nvim.notify")

  --- Run `body` with `vim.notify` recorded, then wait for `n` reports.
  local function recorded(n, body)
    local seen = {}
    local original = vim.notify
    vim.notify = function(msg, level)
      seen[#seen + 1] = { msg = msg, level = level }
    end
    local ok, err = pcall(function()
      body()
      vim.wait(2000, function()
        return #seen >= n
      end, 5)
    end)
    vim.notify = original
    if not ok then
      error(err, 0)
    end
    return seen
  end

  -- ── shared: one start, every waiter answered ────────────────────────────
  local starts, finish = 0, nil
  local got = {}
  local function start(done)
    starts = starts + 1
    finish = done
  end
  local function waiter(name)
    return function(a, b, c)
      got[#got + 1] = table.concat({ name, tostring(a), tostring(b), tostring(c) }, " ")
    end
  end
  H.eq(async.shared("spec.one", start, waiter("x")), true, "shared: the first call starts")
  H.eq(async.shared("spec.one", start, waiter("y")), false, "shared: the second call joins")
  H.eq(async.shared("spec.one", start), false, "shared: a call without cb joins too")
  H.eq(starts, 1, "shared: start ran once")
  H.eq(#got, 0, "shared: nothing is answered before done")
  finish(1, nil, 3)
  H.eq(table.concat(got, ";"), "x 1 nil 3;y 1 nil 3", "shared: all waiters, in order, all values")
  finish(2)
  H.eq(#got, 2, "shared: a second done is ignored")

  -- another key is its own round, and a finished key starts again
  local old_finish = finish
  async.shared("spec.one", start, waiter("z"))
  async.shared("spec.two", start, waiter("w"))
  H.eq(starts, 3, "shared: a finished key and another key each start")
  old_finish("stale")
  H.eq(#got, 2, "shared: an old done does not answer the new round")

  -- ── shared: a waiter asking again starts new work ───────────────────────
  local again
  local first
  async.shared("spec.again", function(done)
    first = done
  end, function()
    again = async.shared("spec.again", function() end)
  end)
  first()
  H.eq(again, true, "shared: the key is free before the waiters run")

  -- ── shared: a throwing waiter does not stop the others ──────────────────
  local second_answered, release = false, nil
  local seen = recorded(1, function()
    async.shared("spec.throwing-waiter", function(done)
      release = done
    end, function()
      error("waiter boom")
    end)
    async.shared("spec.throwing-waiter", function() end, function()
      second_answered = true
    end)
    release()
  end)
  H.ok(second_answered, "shared: the waiter after a throwing one is answered")
  H.ok(
    seen[1] and seen[1].msg:find("waiter boom", 1, true),
    "shared: the waiter's error is reported"
  )

  -- ── shared: a throwing start frees the key and answers with the error ───
  local result, failure = "untouched", nil
  async.shared("spec.throwing-start", function()
    error("start boom")
  end, function(r, e)
    result, failure = r, e
  end)
  H.eq(result, nil, "shared: a throwing start gives no result")
  H.ok(tostring(failure):find("start boom", 1, true), "shared: ... and the error")
  H.eq(
    async.shared("spec.throwing-start", function() end),
    true,
    "shared: the key is free after start threw"
  )

  -- `error(nil)` must not read as success
  async.shared("spec.nil-error", function()
    error(nil)
  end, function(_, e)
    failure = e
  end)
  H.ok(failure, "shared: error(nil) in start still arrives as an error")

  -- nobody waits for a throwing start: the error must not vanish
  seen = recorded(1, function()
    async.shared("spec.unwaited-throw", function()
      error("unwaited boom")
    end)
  end)
  H.ok(
    seen[1] and seen[1].msg:find("unwaited boom", 1, true),
    "shared: a throwing start without waiters is reported"
  )

  -- a start that answers and then throws: one answer, the error is reported
  local answers = {}
  seen = recorded(1, function()
    async.shared("spec.done-then-throw", function(done)
      done("fine")
      error("late boom")
    end, function(r)
      answers[#answers + 1] = r
    end)
  end)
  H.eq(table.concat(answers, ","), "fine", "shared: done before the throw is the answer")
  H.ok(
    seen[1] and seen[1].msg:find("late boom", 1, true),
    "shared: the late error is not swallowed"
  )

  H.eq(pcall(async.shared, nil, function() end), false, "shared: a nil key raises")
  H.eq(pcall(async.shared, "spec.bad", nil), false, "shared: a missing start raises")
  H.eq(async.shared("spec.bad", function() end), true, "shared: a refused call leaves no busy key")

  -- ── sorted_keys ─────────────────────────────────────────────────────────
  H.eq(
    table.concat(tables.sorted_keys({ b = 1, a = 2, c = 3 }), ","),
    "a,b,c",
    "sorted_keys: string keys"
  )
  H.eq(#tables.sorted_keys({}), 0, "sorted_keys: empty table")
  local mixed = tables.sorted_keys({ b = true, [10] = true, [2] = true, a = true, [true] = 1 })
  local shown = {}
  for i, k in ipairs(mixed) do
    shown[i] = tostring(k)
  end
  H.eq(table.concat(shown, ","), "2,10,a,b,true", "sorted_keys: mixed keys do not raise")
  H.eq(
    table.concat(
      tables.sorted_keys({ a = 1, b = 2 }, function(x, y)
        return x > y
      end),
      ","
    ),
    "b,a",
    "sorted_keys: the comparator decides"
  )

  -- ── notify: once per key ────────────────────────────────────────────────
  local n = notify.create("[spec]")
  local sent = {}
  seen = recorded(3, function()
    sent[#sent + 1] = n.once("k", "first", "warn")
    sent[#sent + 1] = n.once("k", "second")
    sent[#sent + 1] = n.once("other", "third")
    sent[#sent + 1] = notify.create("[spec]").once("k", "fourth", vim.log.levels.ERROR)
  end)
  H.eq(vim.inspect(sent), vim.inspect({ true, false, true, true }), "once: says whether it sent")
  H.eq(#seen, 3, "once: one message per key and notifier")
  H.eq(seen[1].msg, "[spec] first", "once: the prefix is kept")
  H.eq(seen[1].level, vim.log.levels.WARN, "once: a level name works")
  H.eq(seen[2].level, vim.log.levels.INFO, "once: the default level is INFO")
  H.eq(seen[3].level, vim.log.levels.ERROR, "once: a numeric level works")
  H.eq(pcall(n.once, nil, "msg"), false, "once: a nil key raises")
end
