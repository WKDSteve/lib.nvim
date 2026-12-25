-- TESTS/patterns_detect_link_spec.lua -- lib.nvim.patterns.detect, the second pass over a tree
--
-- A registry whose reader lives in another file: `scan` connects the two and raises the finding from 0.6 to
-- 0.9 with the place of the read. Every positive here is one way a table gets from the writer to the reader;
-- the negatives are what looks like a read and is none.
return function(H)
  local eq, ok = H.eq, H.ok
  local detect = require("lib.nvim.patterns.detect")

  ---@param files table<string, string>
  ---@return string
  local function tree(files)
    local root = vim.fn.tempname():gsub("\\", "/")
    for rel, src in pairs(files) do
      local path = root .. "/" .. rel
      vim.fn.mkdir(vim.fs.dirname(path), "p")
      local f = assert(io.open(path, "wb"))
      f:write(src)
      f:close()
    end
    return root
  end

  ---The registry findings of a tree as "path confidence reader".
  ---@param files table<string, string>
  ---@param opts? table
  ---@param below? string  # scan this folder of the tree instead
  ---@return string, table[]
  local function registries(files, opts, below)
    local root = tree(files)
    local found = assert(detect.scan(below and (root .. "/" .. below) or root, opts))
    vim.fn.delete(root, "rf")
    local out, list = {}, {}
    for _, f in ipairs(found) do
      if f.pattern == "registry" and not f.uses_lib then
        list[#list + 1] = f
        local reader = f.reader and (f.reader.path .. ":" .. f.reader.line) or "-"
        out[#out + 1] = ("%s %s %s"):format(f.path, f.confidence, reader)
      end
    end
    return table.concat(out, " | "), list
  end

  -- a field of the module table
  local FIELD = [[
local M = {}
M.providers = {}
function M.register(id, fn)
  M.providers[id] = fn
end
return M
]]

  -- a file local, exported as a field
  local EXPORTED = [[
local providers = {}
local M = {}
function M.register(id, fn)
  providers[id] = fn
end
M.list = providers
return M
]]

  local function ways()
    local seen, list = registries({
      ["lua/reg/init.lua"] = FIELD,
      ["lua/use.lua"] = 'local reg = require("reg")\nfor _, fn in pairs(reg.providers) do fn() end\n',
    })
    eq(seen, "lua/reg/init.lua 0.9 lua/use.lua:2", "a field of the module")
    eq(list[1].reason, "`register` stores into `M.providers`, `lua/use.lua:2` reads it")

    eq(
      registries({
        ["lua/a/reg.lua"] = EXPORTED,
        ["lua/a/get.lua"] = 'return function(id)\n  return require("a.reg").list[id]\nend\n',
      }),
      "lua/a/reg.lua 0.9 lua/a/get.lua:2",
      "a local exported as a field, read through require(...) itself"
    )

    eq(
      registries({
        ["lua/r.lua"] = [[
local handlers = {}
local function register(event, fn)
  handlers[event] = fn
end
return { register = register, handlers = handlers }
]],
        ["lua/fire.lua"] = 'local ok, r = pcall(require, "r")\nlocal h = r.handlers\nlocal f = h.save\nf()\n',
      }),
      "lua/r.lua 0.9 lua/fire.lua:3",
      "a returned constructor, pcall(require) and an alias of an alias"
    )

    eq(
      registries({
        ["lua/m.lua"] = "local M = {}\nfunction M.register(n, f)\n  M[n] = f\nend\nreturn M\n",
        ["lua/u.lua"] = 'local m = require("m")\nlocal function run(n)\n  return m[n]\nend\n',
      }),
      "lua/m.lua 0.9 lua/u.lua:3",
      "the module itself is the table"
    )

    eq(
      registries({
        ["lua/state.lua"] = "return { hooks = {} }\n",
        ["lua/api.lua"] = [[
local state = require("state")
local M = {}
function M.register(fn)
  table.insert(state.hooks, fn)
end
return M
]],
        ["lua/run.lua"] = 'for _, h in ipairs(require("state").hooks) do h() end\n',
      }),
      "lua/api.lua 0.9 lua/run.lua:1",
      "writer and reader meet in a third module"
    )

    eq(
      registries({
        ["lua/state.lua"] = [[
local M = { hooks = {} }
function M.run()
  for _, h in ipairs(M.hooks) do h() end
end
return M
]],
        ["lua/api.lua"] = [[
local state = require("state")
local M = {}
function M.register(fn)
  state.hooks[#state.hooks + 1] = fn
end
return M
]],
      }),
      "lua/api.lua 0.9 lua/state.lua:3",
      "the owner of the table reads it"
    )

    eq(
      registries({
        ["lua/pkg/reg.lua"] = FIELD,
        ["lua/pkg/use.lua"] = 'local n = #require("pkg.reg").providers\n',
      }, nil, "lua/pkg"),
      "reg.lua 0.9 use.lua:1",
      "a scanned folder below lua/ keeps the module names"
    )

    eq(
      registries({
        ["lua/reg.lua"] = FIELD,
        ["lua/z.lua"] = 'return require("reg").providers\n',
        ["lua/b.lua"] = 'local x = require("reg").providers.one\n',
      }),
      "lua/reg.lua 0.9 lua/b.lua:1",
      "the first reader by path"
    )
  end

  local function not_read()
    local function quiet(reader, message, writer)
      eq(
        registries({ ["lua/reg.lua"] = writer or FIELD, ["lua/use.lua"] = reader }),
        "lua/reg.lua 0.6 -",
        message
      )
    end

    quiet(
      [[
local reg = require("reg")
reg.providers.one = nil
reg.providers[name] = nil
table.insert(reg.providers, value)
reg.providers = {}
]],
      "writes only"
    )
    quiet(
      'local other = require("other")\nfor k in pairs(other.providers) do end\n',
      "another module"
    )
    quiet(
      [[
local reg = require("reg")
local M = {}
function M.register_default()
  if not reg.providers.x then end
end
return M
]],
      "a read inside a register function"
    )
    quiet(
      'local reg = require("reg")\nlocal function f(reg)\n  return reg.providers\nend\n',
      "a parameter of the same name"
    )
    quiet('local reg = require("reg")\nlocal list = reg.providers\n', "an alias nobody uses")
    quiet(
      'local reg = require("reg")\nreg.register("a", print)\nreg.setup({ providers = 1 })\n',
      "calls into the module"
    )

    -- the module is the table: a call of one of its functions is no read of an entry
    quiet(
      'local m = require("reg")\nm.register("a", print)\nm.setup()\n',
      "function calls on a module that is the table",
      "local M = {}\nfunction M.register(n, f)\n  M[n] = f\nend\nreturn M\n"
    )
    quiet(
      'local reg = require("reg")\nfor _, p in pairs(reg.providers) do end\n',
      "a local nobody exports",
      "local providers = {}\nlocal M = {}\nfunction M.register(id, fn)\n  providers[id] = fn\nend\nreturn M\n"
    )

    eq(
      registries({
        ["lua/reg.lua"] = FIELD,
        ["TESTS/use.lua"] = 'for _ in pairs(require("reg").providers) do end\n',
      }),
      "lua/reg.lua 0.6 -",
      "a test is no reader"
    )
  end

  local function edges()
    local MODULE = "local M = {}\nfunction M.register(n, f)\n  M[n] = f\nend\nreturn M\n"
    eq(
      registries({
        ["lua/m.lua"] = MODULE,
        ["lua/u.lua"] = 'local m = require("m")\nlocal names = vim.tbl_map(tostring, m)\n',
      }),
      "lua/m.lua 0.9 lua/u.lua:2",
      "the table is the second argument of vim.tbl_map"
    )

    eq(
      registries({
        ["lua/reg.lua"] = FIELD,
        ["lua/use.lua"] = 'local reg = require("reg")\nfunction reg.providers.extra() end\n',
      }),
      "lua/reg.lua 0.6 -",
      "a function declared in the table is a write"
    )

    -- `t = t.a1`, `t = t.a2` after a require (walking down a tree): what a name may stand for must stay
    -- small, not double with every line
    local function cpu_ms()
      local r = vim.uv.getrusage()
      return (r.utime.sec + r.stime.sec) * 1000 + (r.utime.usec + r.stime.usec) / 1000
    end
    local chain = { 'local t = require("reg")' }
    for i = 1, 15 do
      chain[#chain + 1] = "t = t.a" .. i
    end
    local before = cpu_ms()
    eq(
      registries({ ["lua/reg.lua"] = FIELD, ["lua/use.lua"] = table.concat(chain, "\n") }),
      "lua/reg.lua 0.6 -"
    )
    ok(cpu_ms() - before < 1000, ("a chain of aliases took %.0f ms"):format(cpu_ms() - before))
  end

  local function options()
    local files = {
      ["lua/reg.lua"] = FIELD,
      ["lua/lone.lua"] = EXPORTED,
      ["lua/use.lua"] = 'for _ in pairs(require("reg").providers) do end\n',
    }
    eq(
      registries(files, { min_confidence = 0.8 }),
      "lua/reg.lua 0.9 lua/use.lua:1",
      "the floor is applied after the files are connected"
    )
    eq(registries(files, { min_confidence = 0.95 }), "")
    eq(registries(files, { patterns = { "memoize" } }), "")

    -- one file on its own stays what it was
    local alone = assert(detect.scan_source(FIELD))
    eq(alone[1].confidence, 0.6)
    eq(alone[1].reader, nil)

    -- the scan in steps connects the same
    local root = tree(files)
    local ref = detect.scan(root)
    local found
    assert(detect.scan_steps(root, { budget_ms = 0 }, function(f)
      found = f
    end))
    ok(
      vim.wait(30000, function()
        return found ~= nil
      end, 5),
      "the scan in steps did not finish"
    )
    ok(vim.deep_equal(found, ref), "steps: " .. vim.inspect(found))
    vim.fn.delete(root, "rf")
  end

  local blocks = { ways, not_read, edges, options }
  local failed = {}
  for i, block in ipairs(blocks) do
    local okb, err = pcall(block)
    if not okb then
      failed[#failed + 1] = ("block %d: %s"):format(i, tostring(err))
    end
  end
  ok(#failed == 0, table.concat(failed, "\n"))
end
