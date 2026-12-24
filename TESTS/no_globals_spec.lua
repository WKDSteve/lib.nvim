-- TESTS/no_globals_spec.lua -- loading a module of lib.nvim creates no global. Every plugin that uses the module would
-- be blamed for it (conformance check K11). All modules are loaded in a Neovim of their own.

return function(H)
  local eq, ok = H.eq, H.ok

  local ALLOWED = {
    -- a reloaded copy finds the old one through it, takes over its recording and silences it
    __lib_nvim_keymap_tap = true,
  }

  -- prints one JSON object: how many modules there are and loaded, and the new keys of _G with the module that made them
  local child = H.tmpfile(".lua")
  vim.fn.writefile(
    vim.split(
      [[
local root = vim.fs.normalize(arg[1])
vim.opt.rtp:prepend(root)
-- a file of Neovim itself that makes two globals; in 0.13 `vim.health` loads it
pcall(require, "coxpcall")
local before = {}
for key in pairs(_G) do
  before[key] = true
end
local out = { count = 0, loaded = 0, new = {} }
local names = {}
for path in vim.fs.dir(root .. "/lua/lib", { depth = 50 }) do
  local name = path:match("^(.+)%.lua$")
  if name and not name:find("@types", 1, true) then
    names[#names + 1] = "lib." .. name:gsub("/init$", ""):gsub("/", ".")
  end
end
table.sort(names)
for _, name in ipairs(names) do
  out.count = out.count + 1
  -- one that needs something that is not there may fail
  if pcall(require, name) then
    out.loaded = out.loaded + 1
  end
  for key in pairs(_G) do
    if not before[key] then
      before[key] = true
      out.new[#out.new + 1] = { key = tostring(key), by = name }
    end
  end
end
io.stdout:write("\nRESULT " .. vim.json.encode(out) .. "\n")
]],
      "\n"
    ),
    child
  )

  ---@param root string
  ---@return { count: integer, loaded: integer, new: { key: string, by: string }[] }
  local function load_all(root)
    local argv = { vim.v.progpath, "--clean", "-n", "-i", "NONE", "--headless", "-l", child, root }
    local res = vim.system(argv, { text = true }):wait(60000)
    local said = (res.stdout or ""):match("RESULT ([^\r\n]+)")
    ok(said, "the modules were loaded: " .. tostring(res.stderr))
    return vim.json.decode(said)
  end

  -- it sees a global, also one of a module that fails
  local other = vim.fn.tempname()
  vim.fn.mkdir(other .. "/lua/lib/sub", "p")
  vim.fn.writefile({ "return {}" }, other .. "/lua/lib/good.lua")
  vim.fn.writefile({ "rawset(_G, 'made', 1)", "error('x')" }, other .. "/lua/lib/sub/init.lua")
  local seen = load_all(other)
  vim.fn.delete(other, "rf")
  eq(seen.count .. " " .. seen.loaded, "2 1", "both modules were tried")
  eq(
    #seen.new == 1 and seen.new[1].key .. " " .. seen.new[1].by,
    "made lib.sub",
    "a global is seen"
  )

  local here = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
  local all = load_all(vim.fn.fnamemodify(here, ":p"))
  ok(
    all.count > 300 and all.loaded > all.count * 0.9,
    "most modules load: " .. all.loaded .. " of " .. all.count
  )
  local new = {}
  for _, entry in ipairs(all.new) do
    if not ALLOWED[entry.key] then
      new[#new + 1] = entry.key .. " (" .. entry.by .. ")"
    end
  end
  eq(table.concat(new, ", "), "", "loading the modules creates no global")
end
