-- TESTS/frecency_two_instances_spec.lua -- two Neovims on one frecency file: each adds its visits to those of the other.
-- `_reset_handles` gives the second handle that a second Neovim would have.

return function(H)
  local frecency = require("lib.nvim.frecency")
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local function open()
    frecency._reset_handles()
    return frecency.store({ namespace = "two", dir = dir, autoflush = false })
  end
  local function saved()
    local out = {}
    for key, entry in pairs(vim.json.decode(vim.fn.readfile(dir .. "/two.json")[1]).data) do
      out[#out + 1] = key .. "=" .. entry.count
    end
    table.sort(out)
    return table.concat(out, " ")
  end

  local one, two = open(), open()
  one:record("shared")
  one:record("one")
  two:record("shared")
  two:record("two")
  H.eq(one:flush(), true, "the first one writes")
  H.eq(two:flush(), true, "the second one writes")
  H.eq(saved(), "one=1 shared=2 two=1", "nothing is lost")
  H.ok(two:score("one") > 0, "the second one knows the visits of the first one from now on")

  two:record("two")
  two:flush()
  H.eq(two:flush(), true, "nothing to write")
  H.eq(saved(), "one=1 shared=2 two=2", "a visit is counted once, however often it is flushed")

  -- a seed is for an empty store: not when the other one has written meanwhile
  one:clear()
  local seeder, other = open(), open()
  seeder:seed({ old = { count = 9, last = 1 } })
  other:record("new")
  other:flush()
  seeder:record("mine")
  seeder:flush()
  H.eq(saved(), "mine=1 new=1", "the seed does not go over it")

  -- unreadable at the first visit, readable at the second flush
  vim.fn.rename(dir .. "/two.json", dir .. "/aside")
  vim.fn.mkdir(dir .. "/two.json")
  local real_notify = vim.notify
  vim.notify = function() end
  local late = open()
  late:record("late")
  H.eq((late:flush()), false, "refused while the file cannot be read")
  vim.notify = real_notify
  vim.fn.delete(dir .. "/two.json", "d")
  vim.fn.rename(dir .. "/aside", dir .. "/two.json")
  H.eq((late:flush()), true, "written once it can")
  H.eq(saved(), "late=1 mine=1 new=1", "beside what the file held")

  frecency._reset_handles()
  vim.fn.delete(dir, "rf")
end
