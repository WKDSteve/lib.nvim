-- TESTS/support/spec_limit.lua -- how long TESTS/run.lua gives one spec before it ends the run: what the head of the
-- spec declares for testing.nvim (`-- @timeout file=<ms>`), else the default. A spec that may take 15 minutes under
-- testing.nvim was ended by the shorter limit of this runner.

---@param head string The text of the spec; only its leading comment lines are read.
---@param default_s number
---@return number seconds
return function(head, default_s)
  for line in head:gmatch("[^\n]*") do
    if line ~= "" and line ~= "\r" then
      if not line:find("^%-%-") then
        break
      end
      local ms = tonumber(line:match("^%-%-%s*@timeout%s.-%f[%a]file=(%d+)"))
      if ms then
        return ms / 1000
      end
    end
  end
  return default_s
end
