-- TESTS/pick_core_topk_spec.lua — lib.nvim.pick.core.topk: the best k of many, in order when read
--
-- The heap is held against the plain answer (sort everything, take the first k) on generated data with many
-- equal scores, for several k. The order is total (score, then tie-break key, then index), so the kept set and
-- its order must not depend on the order the entries arrive in.

return function(H)
  local topk = require("lib.nvim.pick.core.topk")

  -- a small generator of its own: the same numbers on every host and every run
  local seed = 20261224
  local function rnd(n)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed % n + 1
  end

  ---@param entries { [1]: integer, [2]: integer, [3]: integer }[] idx, score, tie
  ---@param k integer
  ---@return integer[]
  local function plain(entries, k)
    local sorted = vim.list_slice(entries)
    table.sort(sorted, function(a, b)
      if a[2] ~= b[2] then
        return a[2] > b[2]
      end
      if a[3] ~= b[3] then
        return a[3] > b[3]
      end
      return a[1] < b[1]
    end)
    local out = {}
    for i = 1, math.min(k, #sorted) do
      out[i] = sorted[i][1]
    end
    return out
  end

  local function same(got, want, msg)
    H.eq(#got, #want, msg .. ": number of entries")
    for i = 1, #want do
      if got[i] ~= want[i] then
        error(("FAIL %s: entry %d is %s, expected %s"):format(msg, i, got[i], want[i]))
      end
    end
  end

  -- ── against the full sort ────────────────────────────────────────────────────────────────────────────────
  for _, n in ipairs({ 0, 1, 2, 7, 300, 5000 }) do
    local entries = {}
    for i = 1, n do
      -- few distinct scores and keys: most of the order is decided by the later criteria
      entries[i] = { i, rnd(12), rnd(4) }
    end
    for _, k in ipairs({ 1, 2, 3, 10, 299, 300, 301, 6000 }) do
      local heap = topk.new(k)
      for _, e in ipairs(entries) do
        heap:push(e[1], e[2], e[3])
      end
      same(heap:sorted(), plain(entries, k), ("n=%d k=%d in order"):format(n, k))
      H.eq(heap:count(), math.min(n, k))

      -- the same entries the other way round, and shuffled: the same answer
      local back = topk.new(k)
      for i = n, 1, -1 do
        back:push(entries[i][1], entries[i][2], entries[i][3])
      end
      same(back:sorted(), plain(entries, k), ("n=%d k=%d backwards"):format(n, k))
      local shuffled = vim.list_slice(entries)
      for i = #shuffled, 2, -1 do
        local j = rnd(i)
        shuffled[i], shuffled[j] = shuffled[j], shuffled[i]
      end
      local mixed = topk.new(k)
      for _, e in ipairs(shuffled) do
        mixed:push(e[1], e[2], e[3])
      end
      same(mixed:sorted(), plain(entries, k), ("n=%d k=%d shuffled"):format(n, k))
    end
  end

  -- ── what push answers ────────────────────────────────────────────────────────────────────────────────────
  do
    local heap = topk.new(2)
    H.eq(heap:push(1, 10, 0), true, "room left: kept")
    H.eq(heap:push(2, 20, 0), true)
    H.eq(heap:push(3, 5, 0), false, "worse than the worst kept one: not kept")
    H.eq(heap:push(4, 10, 0), false, "equal to the worst but a later index: not kept")
    H.eq(heap:push(5, 10, 1), true, "equal score, better key: kept")
    same(heap:sorted(), { 2, 5 }, "after the pushes")
    H.eq(heap:push(0, 10, 1), true, "equal score and key, earlier index: kept")
    same(heap:sorted(), { 2, 0 }, "the earlier index won")
    H.eq(heap:count(), 2)
  end

  -- ── the order is put together once per change ────────────────────────────────────────────────────────────
  do
    local heap = topk.new(3)
    heap:push(1, 1, 0)
    heap:push(2, 2, 0)
    local first = heap:sorted()
    H.ok(rawequal(first, heap:sorted()), "reading twice sorts once")
    heap:push(3, 0, 0)
    local second = heap:sorted()
    H.ok(not rawequal(first, second), "a kept entry makes a new order")
    same(second, { 2, 1, 3 }, "with the new entry")
    heap:push(4, 9, 0) -- replaces the worst
    same(heap:sorted(), { 4, 2, 1 }, "after a replacement")
    local third = heap:sorted()
    H.eq(heap:push(5, -1, 0), false)
    H.ok(rawequal(third, heap:sorted()), "an entry that is not kept leaves the order alone")
    heap:clear()
    H.eq(heap:count(), 0)
    same(heap:sorted(), {}, "cleared")
    heap:push(7, 1, 0)
    same(heap:sorted(), { 7 }, "usable after clear")
  end

  -- ── numbers at the edges ─────────────────────────────────────────────────────────────────────────────────
  do
    local heap = topk.new(3)
    -- the tie-break key of a real match is up to 2^32
    heap:push(1, 65535, 4294967295)
    heap:push(2, 65535, 4294967294)
    heap:push(3, 0, 0)
    heap:push(4, 65535, 4294967295)
    same(heap:sorted(), { 1, 4, 2 }, "large keys")
    H.eq(topk.new(2.9).k, 2, "k is a whole number")
    for _, bad in ipairs({ 0, -1, 0.5, "3", false }) do
      local ok, err = pcall(topk.new, bad)
      H.eq(ok, false, ("k = %s is refused"):format(tostring(bad)))
      H.ok(tostring(err):find("k must be a positive number", 1, true), tostring(err))
    end
  end
end
