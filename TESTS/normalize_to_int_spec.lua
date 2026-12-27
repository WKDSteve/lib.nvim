-- TESTS/normalize_to_int_spec.lua -- lib.nvim.normalize.to_int truncates toward zero, as documented.

return function(H)
  local to_int = require("lib.nvim.normalize").to_int

  H.eq(to_int(-1.5), -1, "to_int: -1.5 truncates toward zero")
  H.eq(to_int("-3.7"), -3, "to_int: a negative string truncates toward zero")
  H.eq(to_int(3.7), 3, "to_int: a positive value is unchanged")
  H.eq(to_int(-2), -2, "to_int: a negative integer is unchanged")
  H.eq(to_int(-1.5, 0, 9), 0, "to_int: clamping applies after truncation")
  -- a value in (-1, 0) is zero, not the float negative zero that prints as "-0"
  H.eq(tostring(to_int(-0.5)), "0", "to_int: -0.5 gives a plain 0")
  for _, v in ipairs({ "nan", "inf", "-inf", 0 / 0, math.huge, -math.huge }) do
    H.eq(to_int(v), nil, "to_int: " .. tostring(v) .. " is no integer")
    H.eq(to_int(v, 0, 9), nil, "to_int: nor with bounds, " .. tostring(v))
  end
end
