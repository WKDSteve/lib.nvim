-- TESTS/aggregator_defaults_spec.lua -- three defaults that did not do what their docs promise:
-- `strings.normalize_ws` on the aggregator, the default separator of `normalize.to_string_list`, and the
-- `show_index` of the `time.diff` iterator.

return function(H)
  local eq, ok = H.eq, H.ok

  -- strings: the aggregator re-exports core.normalize_ws
  local strings = require("lib.lua.strings")
  ok(type(strings.normalize_ws) == "function", "strings.normalize_ws is on the aggregator")
  eq(strings.normalize_ws("  a   b  "), "a b", "strings.normalize_ws collapses whitespace")

  -- normalize: the default separator set is comma and whitespace
  local normalize = require("lib.nvim.normalize")
  local list = normalize.to_string_list("a, b,c  d")
  eq(table.concat(list, "|"), "a|b|c|d", "to_string_list splits on commas and spaces by default")
  eq(
    table.concat(normalize.to_string_list("a;b", { sep = ";" }), "|"),
    "a|b",
    "to_string_list takes another set"
  )

  -- time.diff: the index is shown only when asked for
  local d = require("lib.lua.time.diff")()
  d.start()
  d.check()
  d.reset_iterator("Step")
  ok(
    d.next(nil, "ms"):match("^Step %d+%.%d+ms$") ~= nil,
    "reset_iterator without show_index shows no index"
  )
  d.reset_iterator("Step", true)
  ok(d.next(nil, "ms"):match("^Step 1: ") ~= nil, "reset_iterator with show_index shows the index")
  d.reset_iterator("Step", false)
  ok(d.next(nil, "ms"):match("^Step %d+%.%d+ms$") ~= nil, "show_index = false shows no index")
end
