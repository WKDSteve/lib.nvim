-- TESTS/time_diff_calc_spec.lua -- `calc_diff` of `lib.lua.time.diff`: against "average" and "median" a checkpoint stands
-- with its own interval.

return function(H)
  local eq = H.eq
  local diff = require("lib.lua.time.diff")()

  -- checkpoints at fixed times: intervals of 10, 20 and 60
  diff.check()
  diff.check()
  diff.check()
  diff._start = 1000
  diff._checks = { 1010, 1030, 1090 }
  diff._stats_cache = nil

  eq(diff.calc_diff(3, "average"), 30, "calc_diff: interval 3 (60) against the average (30)")
  eq(diff.calc_diff("average", 2), 10, "calc_diff: the same with the keyword first")
  eq(diff.calc_diff(3, "median"), 40, "calc_diff: interval 3 (60) against the median (20)")
  eq(diff.calc_diff(1, "avg"), 20, "calc_diff: the first interval, and the short keyword")

  eq(diff.calc_diff(1, 3), 80, "calc_diff: two checkpoints are still the time between them")
  eq(diff.calc_diff(3, "fastest"), 80, "calc_diff: fastest keeps the time since the start")
end
