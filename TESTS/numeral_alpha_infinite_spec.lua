-- TESTS/numeral_alpha_infinite_spec.lua -- alpha.to_alpha answers infinity with nil and a reason, it does not raise.

return function(H)
  local alpha = require("lib.lua.numeral.alpha")

  local ok, result, err = pcall(alpha.to_alpha, math.huge)

  H.ok(ok, "to_alpha(inf) does not raise: " .. tostring(result))
  H.eq(result, nil, "to_alpha(inf) has no result")
  H.eq(err, "out of range", "to_alpha(inf) says why")
  H.eq(alpha.to_alpha(27), "aa", "finite values still convert")
end
