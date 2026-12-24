-- TESTS/frecency_spec.lua — lib.nvim.frecency
--
-- What these assertions protect, in order of how quietly each would break:
--
--   1. **One handle per namespace.** Two handles on one file each hold their
--      own copy and overwrite the other on flush. That surfaces months later
--      as "my counts sometimes reset", on a machine that is not the one this
--      was written on.
--   2. **Recency beats raw frequency.** The point of frecency over a
--      visit counter is that something picked twice this hour outranks
--      something picked five times last year. A regression here still passes
--      any "does it count" test.
--   3. **A zero is absent, not present.** `lookup` omits keys that score
--      nothing, so no consumer has to test for both shapes.

return function(H)
  local eq, ok = H.eq, H.ok
  local frecency = require("lib.nvim.frecency")

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")

  ---A fresh store on its own namespace, never auto-flushing (a spec must not
  ---leave a `VimLeavePre` autocmd behind for every case it opens).
  ---@param namespace string
  ---@param opts? table
  local function open(namespace, opts)
    return frecency.store(
      vim.tbl_extend("force", { namespace = namespace, dir = dir, autoflush = false }, opts or {})
    )
  end

  -- --------------------------------------------------------------- scoring
  local s = open("scoring")

  eq(s:score("never-seen"), 0, "frecency: an unrecorded key scores zero")
  eq(next(s:lookup({ "never-seen" })), nil, "frecency: lookup omits a zero rather than listing it")

  s:record("/a/one.lua")
  ok(s:score("/a/one.lua") > 0, "frecency: a recorded key scores above zero")

  s:record("/a/two.lua")
  s:record("/a/two.lua")
  ok(
    s:score("/a/two.lua") > s:score("/a/one.lua"),
    "frecency: at equal recency, more visits scores higher"
  )

  -- Recency beats frequency: five visits a year ago against two just now.
  -- Written straight into the entry table via a reloaded store, because the
  -- alternative is a spec that waits a year.
  local stale = open("recency")
  stale:record("/old.lua")
  stale:flush()

  local path = dir .. "/recency.json"
  local f = assert(io.open(path, "r"), "frecency spec: the store file must exist after flush")
  local saved = vim.json.decode(f:read("*a"))
  f:close()
  saved.data["/old.lua"] = { count = 5, last = os.time() - 400 * 86400 }
  saved.data["/new.lua"] = { count = 2, last = os.time() }
  local fw = assert(io.open(path, "w"), "frecency spec: the store file must be writable")
  fw:write(vim.json.encode(saved))
  fw:close()

  stale:reset()
  ok(
    stale:score("/new.lua") > stale:score("/old.lua"),
    "frecency: two visits today outrank five from last year"
  )

  -- ------------------------------------------------------------ persistence
  local p = open("persist")
  p:record("/kept.lua")
  p:flush()
  p:reset()
  ok(p:score("/kept.lua") > 0, "frecency: a flushed visit survives a reload")

  p:clear()
  eq(p:score("/kept.lua"), 0, "frecency: clear forgets in memory")
  p:reset()
  eq(p:score("/kept.lua"), 0, "frecency: clear forgot on disk too")

  -- ----------------------------------------------------------------- weight
  -- An argument, not a store property: one handle, two weights, and the
  -- second must not be the first one frozen in. That is the whole reason it
  -- is not an option -- a handle lives for the session, a config value does
  -- not.
  local w = open("weighted")
  w:record("/w.lua")
  local plain_score = w:lookup({ "/w.lua" })["/w.lua"]
  local heavy_score = w:lookup({ "/w.lua" }, 10)["/w.lua"]
  ok(plain_score and heavy_score, "frecency: the key scored under both weights")
  ok(
    math.abs(heavy_score - plain_score * 10) < 0.001,
    "frecency: weight scales the looked-up score"
  )
  eq(w:score("/w.lua"), plain_score, "frecency: and leaves the stored score alone")

  -- --------------------------------------------------- one handle, one file
  local first = open("shared")
  local second = open("shared")
  ok(rawequal(first, second), "frecency: the same namespace returns the same handle")

  first:record("/shared.lua")
  ok(
    second:score("/shared.lua") > 0,
    "frecency: a visit recorded through one reference is visible through the other"
  )

  -- A different directory is a different store, even under the same name.
  local other_dir = vim.fn.tempname()
  vim.fn.mkdir(other_dir, "p")
  local elsewhere = frecency.store({ namespace = "shared", dir = other_dir, autoflush = false })
  ok(not rawequal(first, elsewhere), "frecency: dir is part of a store's identity")
  eq(elsewhere:score("/shared.lua"), 0, "frecency: and its entries do not leak across")

  -- ------------------------------------------------------------------- seed
  local fresh = open("seeded")
  eq(
    fresh:seed({
      ["/from/elsewhere.lua"] = { count = 3, last = os.time() },
      -- Deliberately malformed: `seed` must reject this entry, not adopt it.
      ---@diagnostic disable-next-line: assign-type-mismatch
      ["/bad/entry.lua"] = { count = "not a number", last = 0 },
      [""] = { count = 1, last = 0 },
    }),
    true,
    "frecency: seeding an empty store adopts its counts"
  )
  ok(fresh:score("/from/elsewhere.lua") > 0, "frecency: a seeded key scores")
  eq(fresh:score("/bad/entry.lua"), 0, "frecency: a malformed entry is dropped, not adopted")
  eq(fresh:score(""), 0, "frecency: and so is an empty key")

  eq(
    fresh:seed({ ["/second/try.lua"] = { count = 9, last = os.time() } }),
    false,
    "frecency: seeding a store that already holds something is refused"
  )
  eq(fresh:score("/second/try.lua"), 0, "frecency: a refused seed adopts nothing at all")

  fresh:flush()
  fresh:reset()
  ok(fresh:score("/from/elsewhere.lua") > 0, "frecency: a seeded store persists like any other")

  -- ------------------------------------------------------------- guardrails
  eq(
    ---@diagnostic disable-next-line: missing-fields
    pcall(frecency.store, { dir = dir }),
    false,
    "frecency: a store without a namespace is refused, not silently shared"
  )

  -- Deliberately untyped: these are the shapes a caller gets wrong, and the
  -- store has to survive them rather than the annotation having to allow them.
  ---@type any
  local absent = nil

  local guards = open("guards")
  guards:record("")
  guards:record(absent)
  eq(guards:score(""), 0, "frecency: an empty key is not recorded")
  eq(guards:score(absent), 0, "frecency: nor scored")

  -- ---------------------------------------------- unreadable vs. corrupt file
  -- "No file yet" and "the file could not be read" must not collapse into the
  -- same empty table: the second one still holds the only copy of the
  -- history, and a flush over it would be the data loss. A directory on the
  -- store's path makes the read fail on every platform.
  local warnings = {}
  local real_notify = vim.notify
  vim.notify = function(msg, level)
    warnings[#warnings + 1] = { msg = msg, level = level }
  end

  vim.fn.mkdir(dir .. "/unreadable.json", "p")
  local blocked = open("unreadable")
  blocked:record("/late.lua")
  eq(#warnings, 1, "frecency: an unreadable store file is reported once on load")
  local flushed, flush_err = blocked:flush()
  eq(flushed, false, "frecency: flush refuses to overwrite a store it could not read")
  ok(type(flush_err) == "string", "frecency: and says why")
  eq(vim.fn.isdirectory(dir .. "/unreadable.json"), 1, "frecency: the path was left alone")

  -- A corrupt file has already been backed up by cache.disk, so this one is
  -- reported but then overwritten -- refusing forever would block every
  -- future save behind one broken file.
  local corrupt_path = dir .. "/corrupt.json"
  vim.fn.writefile({ "{not json" }, corrupt_path)
  local repaired = open("corrupt")
  repaired:record("/after.lua")
  eq(#warnings, 2, "frecency: a corrupt store file is reported too")
  eq(repaired:flush(), true, "frecency: but a flush over it proceeds")
  eq(
    vim.fn.filereadable(corrupt_path .. ".corrupt"),
    1,
    "frecency: the original bytes survive next to the store"
  )
  repaired:reset()
  ok(repaired:score("/after.lua") > 0, "frecency: and the rewritten store loads cleanly")

  -- A load failure must not latch permanently: flush()'s own comment
  -- promises "a later flush retries once the file is readable again", so
  -- clearing the block must let a later access pick up the real data
  -- instead of refusing forever.
  vim.fn.mkdir(dir .. "/retry.json", "p")
  local retried = open("retry")
  eq(retried:score("/probe.lua"), 0, "frecency: unreadable on the first read scores nothing")
  local warnings_before_retry = #warnings

  vim.fn.delete(dir .. "/retry.json", "rf")
  -- Retries are capped, not unconditional (a permanently broken file must
  -- not turn every read-only score()/lookup() call into a fresh
  -- disk.load() forever); the block was cleared well inside that budget,
  -- so the very next access retries and this time succeeds.
  local ok_after_retry = pcall(function()
    retried:record("/after-retry.lua")
  end)
  ok(ok_after_retry, "frecency: retrying after the block clears does not error")
  local flushed_retry, flush_retry_err = retried:flush()
  eq(flushed_retry, true, "frecency: and flush now succeeds instead of refusing forever")
  eq(flush_retry_err, nil, "frecency: with no error")
  eq(#warnings, warnings_before_retry, "frecency: a successful retry does not warn again")

  -- The retry budget is finite: a file that never becomes readable must not
  -- cost one disk.load() per call for the rest of the session.
  vim.fn.mkdir(dir .. "/stuck.json", "p")
  local stuck = open("stuck")
  local warnings_before_stuck = #warnings
  for _ = 1, 10 do
    stuck:score("/probe.lua")
  end
  ok(
    #warnings - warnings_before_stuck <= 4, -- 1 initial load + MAX_LOAD_RETRIES(3) retries, never 10
    "frecency: a permanently broken file stops retrying after a bounded number of attempts"
  )

  -- The default directory is a real one: a `$` in its name is no variable.
  vim.env.LIB_FRECENCY_SPEC = "expanded"
  H.with_patched(vim.fn, "stdpath", function()
    return dir .. "/$LIB_FRECENCY_SPEC"
  end, function()
    local default = frecency.store({ namespace = "literal", autoflush = false })
    default:record("/a.lua")
    eq(default:flush(), true, "frecency: the default directory is written to")
  end)
  vim.env.LIB_FRECENCY_SPEC = nil
  local stored = "/lib.nvim/frecency/literal.json"
  ok(vim.uv.fs_stat(dir .. "/$LIB_FRECENCY_SPEC" .. stored), "frecency: under its own name")
  eq(vim.uv.fs_stat(dir .. "/expanded" .. stored), nil, "frecency: ... not an expanded one")

  vim.notify = real_notify

  frecency._reset_handles()
end
