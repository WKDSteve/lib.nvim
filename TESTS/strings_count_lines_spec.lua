-- TESTS/strings_count_lines_spec.lua -- count_lines counts blank lines too.

return function(H)
  local count = require("lib.lua.strings.core").count_lines

  H.eq(count(""), 0, "empty text has no line")
  H.eq(count("a"), 1, "one line without a newline")
  H.eq(count("a\n"), 1, "a final newline ends the line, it does not start another")
  H.eq(count("a\nb"), 2, "two lines")
  H.eq(count("a\n\nb"), 3, "a blank line in the middle counts")
  H.eq(count("\n"), 1, "a single blank line")
  H.eq(count("\n\na"), 3, "leading blank lines count")
end
