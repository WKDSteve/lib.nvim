-- TESTS/deps_spec_pkg_values_spec.lua — lib.nvim.deps.spec: a `pkg` value is typed into a terminal by
-- deps.install, so it must be a non-empty string without control characters. A newline would submit the
-- command without the user; a number crashes pm.render.

return function(H)
  local eq = H.eq

  local spec = require("lib.nvim.deps.spec")

  local function parse(pkg)
    return spec.parse_json(vim.json.encode({ tools = { { bin = "x", why = "y", pkg = pkg } } }))
  end

  for label, value in pairs({
    newline = "a\nstart calc",
    carriage_return = "a\rstart calc",
    number = 5,
    empty = "",
    list = { "a" },
  }) do
    local result = parse({ winget = value })
    eq(#result.tools, 0, label .. ": the tool is refused")
    eq(result.errors[1] and result.errors[1].field, "pkg", label .. ": the error names 'pkg'")
  end

  local good = parse({ winget = "Publisher.Name", apt = "poppler-utils" })
  eq(#good.tools, 1, "ordinary package names still pass")
  eq(#good.errors, 0, "no error for them")
end
