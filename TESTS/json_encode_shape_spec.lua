-- TESTS/json_encode_shape_spec.lua -- lib.lua.json.encode: a table that cannot be
-- written without losing data is refused, with the place.
return function(H)
  local eq, ok = H.eq, H.ok
  local encode = require("lib.lua.json.encode")
  local null = require("lib.lua.null")

  local function refused(value, needle, label)
    local out, err = encode(value)
    eq(out, nil, label .. ": no output")
    ok(tostring(err):find(needle, 1, true) ~= nil, label .. ": says where, got " .. tostring(err))
  end

  -- a list with a hole is not turned into an object with number keys
  refused({ "a", nil, "c" }, "list at the top level: item 2 is missing", "a hole")
  refused({ a = { b = { "x", nil, "z" } } }, "list at a.b: item 2 is missing", "below keys")
  refused({ { v = { "a", nil, "c" } } }, "list at [1].v: item 2 is missing", "in a list")
  refused({ l = { nil, "b", "c" } }, "list at l: item 1 is missing", "the first item")
  refused({ l = { [1] = "a", [9] = "b" } }, "item 2 is missing", "it starts like a list")
  eq(encode.pretty({ "a", nil, "c" }), nil, "pretty refuses too")
  local _, err = encode({ "a", nil, "c" })
  ok(tostring(err):find('give the keys as text (["1"])', 1, true) ~= nil, "names the way out")

  -- maps stay maps
  eq(encode({ [200] = "ok", [404] = "no" }), '{"200":"ok","404":"no"}', "far-apart numbers")
  eq(encode({ [2024] = 1 }), '{"2024":1}', "a single year")
  eq(encode({ [1] = "a", [3] = "c", k = 1 }), '{"1":"a","3":"c","k":1}', "with a name")
  eq(encode({ [0] = "a", [1] = "b" }), '{"0":"a","1":"b"}', "an index 0")
  eq(encode({ ["1"] = "a", ["3"] = "c" }), '{"1":"a","3":"c"}', "text keys are the way out")
  -- the null sentinel holds its place
  eq(encode({ "a", null.NULL, "c" }), '["a",null,"c"]', "a null item is no hole")
  -- a table marked as an object is one, whatever its keys
  local marked = vim.empty_dict()
  marked[1], marked[3] = "a", "c"
  eq(encode(marked), '{"1":"a","3":"c"}', "vim.empty_dict()")

  -- two keys with one text: a reader would keep only one of the values
  refused({ [1] = "a", ["1"] = "b" }, 'two keys are written as "1"', "number and text key")
  refused({ m = { [2.5] = 1, ["2.5"] = 2 } }, 'table at m: two keys are written as "2.5"', "float")
end
