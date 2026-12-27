-- TESTS/strings_format_bytes_spec.lua -- a size that rounds up to 1024 of a unit is written in the next one.

return function(H)
  local fmt = require("lib.lua.strings.format").format_bytes

  H.eq(fmt(1024 * 1024 - 1), "1.0 MB", "just below 1 MB")
  H.eq(fmt(1024 * 1024 * 1024 - 1), "1.0 GB", "just below 1 GB")
  H.eq(fmt(1023.96 * 1024), "1.0 MB", "rounds up to 1024.0 KB")
  H.eq(fmt(1023.9 * 1024), "1023.9 KB", "stays in KB when it does not round up")
  H.eq(fmt(1023.6 * 1024, 0), "1 MB", "with no decimals the rounding starts earlier")
  H.eq(fmt(1024 ^ 6), "1024.0 PB", "there is no unit above PB")
end
