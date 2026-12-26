-- TESTS/spec_limit_spec.lua -- the limit TESTS/run.lua gives a spec is the one the spec declares.

return function(H)
  local eq = H.eq
  local dir = vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2)))
  local limit = dofile(dir .. "/support/spec_limit.lua")

  eq(limit("-- a spec\n-- @timeout file=900000\nreturn 1\n", 300), 900, "spec_limit: file=")
  eq(limit("-- @timeout case=480000 file=480000\r\n", 300), 480, "spec_limit: after case=")
  eq(limit("-- a spec\n\n-- @timeout file=180000\n", 300), 180, "spec_limit: past an empty line")
  eq(limit("-- @timeout case=1000\n", 300), 300, "spec_limit: no file limit")
  eq(limit("-- a spec\nreturn 1\n-- @timeout file=900000\n", 300), 300, "spec_limit: head only")

  -- the two specs that were cut short
  for name, seconds in pairs({ pick_engine_real_fzf = 900, pick_location_real = 480 }) do
    local f = assert(io.open(dir .. "/" .. name .. "_spec.lua", "rb"))
    local text = f:read("*a")
    f:close()
    eq(limit(text, 300), seconds, "spec_limit: " .. name)
  end
end
