-- TESTS/run_list_spec.lua -- every TESTS/**/*_spec.lua is named in the list of TESTS/run.lua: CI starts the
-- runner only, so a file that is not listed is never run, and nothing says so.

-- A file that is meant to be left out, relative to TESTS/, with the reason.
---@type table<string, string>
local LEFT_OUT = {}

---The `*_spec.lua` files below `tests` that the runner does not know.
---@param tests string  the TESTS folder, with a trailing slash
---@param runner string  the source of its run.lua
---@return string[] unlisted  relative to `tests`, sorted
local function unlisted(tests, runner)
  local list = runner:match("\nlocal specs = {(.-)\n}") or ""
  local listed = {}
  for name in list:gmatch('\n%s*"([^"\n]+)"') do
    listed[name] = true
  end
  local out = {}
  for _, path in ipairs(vim.fn.globpath(tests, "**/*_spec.lua", false, true)) do
    local name = vim.fs.normalize(path):sub(#vim.fs.normalize(tests) + 2)
    if not listed[name] and not LEFT_OUT[name] then
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

return function(H)
  local ok, eq = H.ok, H.eq
  local tests = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/"
  local runner = table.concat(vim.fn.readfile(tests .. "run.lua"), "\n")

  local found = unlisted(tests, runner)
  ok(#found == 0, "not in the list of TESTS/run.lua, so never run: " .. table.concat(found, ", "))

  -- the detector itself: a file that is not listed is named, a commented-out entry does not count
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/sub", "p")
  for _, name in ipairs({ "a_spec.lua", "b_spec.lua", "sub/c_spec.lua", "helper.lua" }) do
    vim.fn.writefile({}, dir .. "/" .. name)
  end
  local fake = 'x\nlocal specs = {\n  "a_spec.lua",\n  -- "b_spec.lua",\n}\n'
  eq(
    table.concat(unlisted(dir .. "/", fake), " "),
    "b_spec.lua sub/c_spec.lua",
    "unlisted files are found"
  )
  vim.fn.delete(dir, "rf")
end
