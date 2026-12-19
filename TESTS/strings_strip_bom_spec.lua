-- TESTS/strings_strip_bom_spec.lua -- lib.lua.strings.core.strip_bom (and its aggregator alias)

return function(H)
  local eq = H.eq
  local bom = "\239\187\191"

  for label, strip_bom in pairs({
    core = require("lib.lua.strings.core").strip_bom,
    aggregator = require("lib.lua.strings").strip_bom,
  }) do
    local text, had = strip_bom(bom .. "abc")
    eq(text, "abc", label .. ": the BOM is removed")
    eq(had, true, label .. ": ... and reported")
    text, had = strip_bom("abc")
    eq(text, "abc", label .. ": no BOM, text unchanged")
    eq(had, false, label .. ": ... and not reported")
    local function check(input, want_text, want_had, what)
      local got, flag = strip_bom(input)
      eq(got, want_text, label .. ": " .. what .. " (text)")
      eq(flag, want_had, label .. ": " .. what .. " (flag)")
    end
    check("", "", false, "empty string")
    check(bom, "", true, "only a BOM")
    check(bom .. bom .. "x", bom .. "x", true, "only one BOM is removed")
    check("a" .. bom, "a" .. bom, false, "a BOM that is not first stays")
    check("\239\187", "\239\187", false, "a partial BOM stays")
  end
end
