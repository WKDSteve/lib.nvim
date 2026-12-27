-- TESTS/tables_empty_input_spec.lua -- an empty input gives a really empty table, without a stray [0] = false.

return function(H)
  local tables = require("lib.lua.tables")
  local array = require("lib.lua.tables.array")
  local dict = require("lib.lua.tables.dict")
  local functional = require("lib.lua.tables.functional")

  local function id(v)
    return v
  end

  local function empty(t, what)
    H.ok(next(t) == nil, what .. " of an empty input has no key at all")
  end

  empty(array.map({}, id), "array.map")
  empty(array.flatten({}), "array.flatten")
  empty(array.flatten({ {}, {} }), "array.flatten (empty parts)")
  empty(array.pluck({}, "k"), "array.pluck")
  empty(functional.map({}, id), "functional.map")
  empty(dict.keys({}), "dict.keys")
  empty(dict.values({}), "dict.values")
  empty(tables.map({}, id), "tables.map")

  -- the non-empty results stay as they were
  H.eq(table.concat(array.map({ 1, 2 }, id), ","), "1,2", "array.map keeps its values")
  H.eq(#dict.keys({ a = 1 }), 1, "dict.keys keeps its keys")
end
