-- TESTS/encode_numbers_spec.lua -- lib.lua.json / lib.lua.yaml encode: a double
-- survives the round trip, an integer that may have lost digits is reported.
return function(H)
  local eq, ok = H.eq, H.ok
  local json = require("lib.lua.json.encode")
  local yaml = require("lib.lua.yaml.encode")

  local doubles = {
    0.1,
    0.1234567890123456,
    0.1 + 0.2,
    1 / 3,
    -2.5,
    123456.7890123456,
    1e-300,
    1e300,
    -1.5e25,
  }
  for _, n in ipairs(doubles) do
    for name, encode in pairs({ json = json, yaml = yaml }) do
      local text = encode({ n })
      local written = text:match("[-+%.%deE]+%d")
      eq(tonumber(written), n, name .. " keeps " .. ("%.17g"):format(n))
    end
  end
  eq(json(0.1), "0.1", "the shortest spelling")
  eq(yaml(1 / 4), "0.25", "the shortest spelling")

  for name, encode in pairs({ json = json, yaml = yaml }) do
    eq(encode(2 ^ 53), "9007199254740992", name .. ": 2^53 is exact")
    eq(encode(-(2 ^ 53)), "-9007199254740992", name .. ": -2^53 is exact")
    for _, big in ipairs({ 2 ^ 53 + 2, 1234567890123456789, -1234567890123456789, 2 ^ 64 }) do
      local text, err = encode({ id = big })
      eq(text, nil, name .. " refuses " .. ("%.17g"):format(big))
      ok(tostring(err):find("2^53", 1, true) ~= nil, name .. " says why, got " .. tostring(err))
    end

    -- number keys keep their digits too: two keys must not become one
    local text = encode({ [1234567890123456] = "a", [1234567890123457] = "b" })
    for _, key in ipairs({ "1234567890123456", "1234567890123457" }) do
      ok(text:find(key, 1, true) ~= nil, name .. " keeps the key " .. key .. ", got " .. text)
    end
    local refused, err = encode({ [2 ^ 53 + 2] = 1 })
    eq(refused, nil, name .. " refuses a key that lost digits")
    ok(tostring(err):find("2^53", 1, true) ~= nil, name .. " says why, got " .. tostring(err))
  end
end
