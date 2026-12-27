-- TESTS/strings_hex_to_string_spec.lua -- a value that is no Unicode scalar value gives "", as documented.

return function(H)
  local hex = require("lib.lua.strings.convert.hex_to_string")

  H.eq(hex("41"), "A", "ASCII")
  H.eq(hex("D7FF"), "\237\159\191", "last code point before the surrogates")
  H.eq(hex("E000"), "\238\128\128", "first code point after the surrogates")
  H.eq(hex("10FFFF"), "\244\143\191\191", "highest code point")
  H.eq(hex("D800"), "", "a surrogate is not a character")
  H.eq(hex("DFFF"), "", "the last surrogate")
  H.eq(hex("110000"), "", "above U+10FFFF")
  H.eq(hex("FFFFFFFF"), "", "far above, which used to raise")
end
