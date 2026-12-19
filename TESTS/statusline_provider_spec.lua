-- TESTS/statusline_provider_spec.lua — lib.nvim.ui.statusline.provider.check holds a module to the contract

return function(H)
  local ok, eq = H.ok, H.eq
  local provider = require("lib.nvim.ui.statusline.provider")

  local function status()
    return "%#Title#x"
  end

  local good, problems =
    provider.check({ status = status, invalidate = function() end, lualine_component = status })
  ok(good, "a full provider passes")
  eq(#problems, 0, "... with no problems")

  good = provider.check({ status = status, lualine_component = status })
  ok(good, "invalidate is optional")

  good, problems = provider.check({ lualine_component = status })
  ok(not good, "no status fails")
  ok(problems[1]:find("status must be a function", 1, true) ~= nil, "... and names it")

  good, problems = provider.check({
    status = function()
      return nil
    end,
    lualine_component = status,
  })
  ok(
    not good and problems[1]:find("must return a string", 1, true) ~= nil,
    "status returning nil fails"
  )

  good, problems = provider.check({
    status = function(buf)
      return buf == nil and "" or error("not set up")
    end,
    lualine_component = status,
  })
  ok(not good and problems[1]:find("raised", 1, true) ~= nil, "status raising on a buffer fails")

  good = provider.check({ status = status, lualine_component = status, invalidate = "no" })
  ok(not good, "a non-function invalidate fails")

  good = provider.check({ status = status })
  ok(not good, "no lualine_component fails")

  good, problems = provider.check("x")
  ok(not good and #problems == 1, "a non-table fails")
end
