---@module 'lib.nvim.patterns.detect.link'
--- The second pass of a scan of a tree: a registry nobody reads in its own file (confidence 0.6) may be
--- read in another file of the repo. The detectors read one file at a time; this module connects two.
---
--- A table is known by the module that holds it and the field path on that module: `("lib/x.lua",
--- "providers")` is `require("lib.x").providers`. The writer's side gets there through what the file
--- returns (`return M`, `M.providers = providers`, `return { providers = providers }`) or through the
--- `require` it writes into (`local state = require("state"); state.providers[id] = fn`); the reader's side
--- through its `require`s and the locals it binds them to. A read is what is left after the writes: an
--- element, a field, a loop over it, the table handed on. Functions named `register*` and `unregister*` do
--- not count as readers, as within one file. Where the module itself is the table (`return providers`),
--- only an element read with a key of its own or a loop counts: `x.name` there is as often a function call.
---
--- Not followed: a module re-exported by another one, a `require` behind an accessor function, a table
--- handed out by a function of the module (that function reads it in the writer's file already).

local detectors = require("lib.nvim.patterns.detect.detectors")

local M = {}

---The functions that read a whole table -> which of their arguments it is.
local ITERATORS = {
  pairs = 1,
  ipairs = 1,
  next = 1,
  ["vim.spairs"] = 1,
  ["vim.iter"] = 1,
  ["vim.tbl_keys"] = 1,
  ["vim.tbl_values"] = 1,
  ["vim.tbl_count"] = 1,
  ["vim.tbl_map"] = 2,
  ["vim.tbl_filter"] = 2,
}

-- A name stands for a handful of tables at most, none deeper than this. Without the bounds a chain such as
-- `t = t.next` doubles what `t` may be with every line.
local MAX_TARGETS = 8
local MAX_DEPTH = 6

local FUNCTION_TYPES = { function_declaration = true, function_definition = true }
local ACCESS_TYPES = {
  dot_index_expression = true,
  bracket_index_expression = true,
  method_index_expression = true,
}

---@class Lib.Patterns.Detect.Target
---@field mod string   # the file of the module, or "=name" for one that is not in the tree
---@field path string  # field path on it, "" for the module itself

---@class Lib.Patterns.Detect.FileEnv
---@field src string
---@field root Lib.Patterns.Detect.Node
---@field index table<string, string>                        # module name -> file
---@field names table<string, Lib.Patterns.Detect.Target[]>  # local name -> what it may stand for

---@param env Lib.Patterns.Detect.FileEnv
---@param n Lib.Patterns.Detect.Node
---@return string
local function text(env, n)
  return vim.treesitter.get_node_text(n, env.src)
end

---The names under which `require` may reach a file of the tree.
---@param root string  # the scanned folder
---@param rel string   # the file below it, with `/`
---@return string
local function module_name(root, rel)
  local name = rel:gsub("%.lua$", "")
  local below = name:match("^lua/(.*)$") or name:match("^.*/lua/(.*)$")
  if below then
    name = below
  else
    -- the scanned folder may itself lie below a `lua/` folder
    local prefix = root:gsub("\\", "/"):match("/lua/(.*)$")
    if prefix then
      name = prefix .. "/" .. name
    end
  end
  return (name:gsub("/init$", ""):gsub("/", "."))
end

---@param env Lib.Patterns.Detect.FileEnv
---@param name string  # as written in a `require`
---@return Lib.Patterns.Detect.Target
local function module_target(env, name)
  name = name:gsub("/", ".")
  return { mod = env.index[name] or ("=" .. name), path = "" }
end

---@param list Lib.Patterns.Detect.Target[]
---@param field string
---@return Lib.Patterns.Detect.Target[]
local function field_of(list, field)
  local out = {}
  for _, t in ipairs(list) do
    local path = t.path == "" and field or (t.path .. "." .. field)
    if select(2, path:gsub("%.", "")) < MAX_DEPTH then
      out[#out + 1] = { mod = t.mod, path = path }
    end
  end
  return out
end

---@param env Lib.Patterns.Detect.FileEnv
---@param n Lib.Patterns.Detect.Node
---@return string?  # the value of a plain string literal
local function string_of(env, n)
  if n:type() ~= "string" then
    return nil
  end
  local content = n:field("content")[1]
  return content and text(env, content) or ""
end

---The module a call `require("x")` asks for.
---@param env Lib.Patterns.Detect.FileEnv
---@param n Lib.Patterns.Detect.Node
---@return string?
local function required(env, n)
  local name, args = n:field("name")[1], n:field("arguments")[1]
  if name and args and text(env, name) == "require" and args:named_child(0) then
    return string_of(env, args:named_child(0))
  end
end

---What an expression may stand for; an empty list when nothing is known.
---@param env Lib.Patterns.Detect.FileEnv
---@param n Lib.Patterns.Detect.Node
---@return Lib.Patterns.Detect.Target[]
local function resolve(env, n)
  local t = n:type()
  if t == "identifier" then
    return env.names[text(env, n)] or {}
  end
  if t == "dot_index_expression" then
    local base, field = n:field("table")[1], n:field("field")[1]
    return (base and field) and field_of(resolve(env, base), text(env, field)) or {}
  end
  if t == "bracket_index_expression" then
    local base, key = n:field("table")[1], n:field("field")[1]
    local literal = key and string_of(env, key)
    return (base and literal) and field_of(resolve(env, base), literal) or {}
  end
  if t == "function_call" then
    local name = required(env, n)
    return name and { module_target(env, name) } or {}
  end
  if t == "parenthesized_expression" then
    local inner = n:named_child(0)
    return inner and resolve(env, inner) or {}
  end
  if t == "binary_expression" then
    -- `require("x").list or {}`
    local left = n:field("left")[1]
    for i = 0, n:child_count() - 1 do
      if left and n:child(i):type() == "or" then
        return resolve(env, left)
      end
    end
  end
  return {}
end

---@param env Lib.Patterns.Detect.FileEnv
---@param name string
---@param targets Lib.Patterns.Detect.Target[]
local function bind(env, name, targets)
  if #targets == 0 then
    return
  end
  local list = env.names[name] or {}
  env.names[name] = list
  for _, t in ipairs(targets) do
    local known = false
    for _, have in ipairs(list) do
      known = known or (have.mod == t.mod and have.path == t.path)
    end
    if not known and #list < MAX_TARGETS then
      list[#list + 1] = { mod = t.mod, path = t.path }
    end
  end
end

---The name (`M`) of what the file returns, and the fields of a returned table constructor.
---@param env Lib.Patterns.Detect.FileEnv
---@return string?, Lib.Patterns.Detect.Node?
local function returned(env)
  for i = env.root:named_child_count() - 1, 0, -1 do
    local top = env.root:named_child(i)
    if top:type() == "return_statement" then
      local list = top:named_child(0)
      local value = list and list:named_child(0)
      if not value then
        return nil
      end
      if value:type() == "identifier" then
        return text(env, value)
      end
      if value:type() == "table_constructor" then
        return nil, value
      end
      local call = value:type() == "function_call" and value:field("name")[1]
      local args = call and text(env, call) == "setmetatable" and value:field("arguments")[1]
      local first = args and args:named_child(0)
      if first and first:type() == "identifier" then
        return text(env, first)
      end
      return nil
    end
  end
end

---`{ name = local_table }`: the fields of a constructor that are a local by name.
---@param env Lib.Patterns.Detect.FileEnv
---@param constructor Lib.Patterns.Detect.Node
---@param file string
local function export_fields(env, constructor, file)
  for i = 0, constructor:named_child_count() - 1 do
    local field = constructor:named_child(i)
    if field:type() == "field" then
      local key, value = field:field("name")[1], field:field("value")[1]
      if key and value and key:type() == "identifier" and value:type() == "identifier" then
        bind(env, text(env, value), { { mod = file, path = text(env, key) } })
      end
    end
  end
end

---The assignments at chunk level: `M.x = y` and `local M = { x = y }` of the returned `M`.
---@param env Lib.Patterns.Detect.FileEnv
---@param name string  # of the returned table
---@param file string
local function export_assignments(env, name, file)
  for i = 0, env.root:named_child_count() - 1 do
    local top = env.root:named_child(i)
    local assign = top:type() == "variable_declaration" and top:named_child(0) or top
    if assign and assign:type() == "assignment_statement" then
      local list, values = assign:named_child(0), assign:named_child(1)
      for j = 0, list:named_child_count() - 1 do
        local target, value = list:named_child(j), values and values:named_child(j)
        if value then
          local written = text(env, target)
          if written == name and value:type() == "table_constructor" then
            export_fields(env, value, file)
          elseif value:type() == "identifier" and written:sub(1, #name + 1) == name .. "." then
            bind(env, text(env, value), { { mod = file, path = written:sub(#name + 2) } })
          end
        end
      end
    end
  end
end

---The names of a file that stand for a module or for a table on one.
---@param src string
---@param root Lib.Patterns.Detect.Node
---@param file string
---@param index table<string, string>
---@return Lib.Patterns.Detect.FileEnv
local function env_of(src, root, file, index)
  ---@type Lib.Patterns.Detect.FileEnv
  local env = { src = src, root = root, index = index, names = {} }

  local name, constructor = returned(env)
  if constructor then
    export_fields(env, constructor, file)
  elseif name then
    bind(env, name, { { mod = file, path = "" } })
    export_assignments(env, name, file)
  end

  detectors.walk(root, function(n)
    if n:type() ~= "assignment_statement" then
      return
    end
    local list, values = n:named_child(0), n:named_child(1)
    if not values then
      return
    end
    local first = values:named_child(0)
    local callee = first and first:type() == "function_call" and first:field("name")[1]
    if callee and text(env, callee) == "pcall" then
      local args = first:field("arguments")[1]
      local fn, module = args and args:named_child(0), args and args:named_child(1)
      local second = list:named_child(1)
      local asked = module and string_of(env, module)
      if fn and text(env, fn) == "require" and asked and second then
        bind(env, text(env, second), { module_target(env, asked) })
      end
      return
    end
    for i = 0, list:named_child_count() - 1 do
      local target, value = list:named_child(i), values:named_child(i)
      if value and target:type() == "identifier" then
        bind(env, text(env, target), resolve(env, value))
      end
    end
  end)
  return env
end

---Is the identifier a name of its own kind (a field, a declaration, a parameter) rather than a use?
---@param n Lib.Patterns.Detect.Node
---@param parent Lib.Patterns.Detect.Node
---@return boolean
local function is_name_only(n, parent)
  local t = parent:type()
  if t == "variable_list" or t == "parameters" then
    return true
  end
  if t == "dot_index_expression" then
    return parent:field("field")[1] == n
  end
  if t == "method_index_expression" then
    return parent:field("method")[1] == n
  end
  if t == "field" or t == "function_declaration" then
    return parent:field("name")[1] == n
  end
  return false
end

---The call `n` is argument number `position` of, as text.
---@param env Lib.Patterns.Detect.FileEnv
---@param n Lib.Patterns.Detect.Node
---@param position integer  # 1-based
---@return string?
local function called_with(env, n, position)
  local args = n:parent()
  if not args or args:type() ~= "arguments" or args:named_child(position - 1) ~= n then
    return nil
  end
  local call = args:parent()
  local name = call and call:field("name")[1]
  return name and text(env, name)
end

---The expression `n` is the table of: `n.a[b]` for `n`.
---@param n Lib.Patterns.Detect.Node
---@return Lib.Patterns.Detect.Node
local function outermost(n)
  local up = n:parent()
  while up and ACCESS_TYPES[up:type()] and up:field("table")[1] == n do
    n, up = up, up:parent()
  end
  return n
end

---@param n Lib.Patterns.Detect.Node
---@return boolean  # `n` is assigned to, or is the name of a declared function
local function is_written(n)
  local up = n:parent()
  if not up then
    return false
  end
  return up:type() == "variable_list"
    or (up:type() == "function_declaration" and up:field("name")[1] == n)
end

---Is the use `n` of the table a read of it?
---@param env Lib.Patterns.Detect.FileEnv
---@param n Lib.Patterns.Detect.Node
---@param is_module boolean  # the table is the module itself
---@return boolean
local function reads(env, n, is_module)
  local parent = n:parent()
  if not parent then
    return false
  end
  if is_module then
    for position = 1, 2 do
      local call = called_with(env, n, position)
      if call and ITERATORS[call] == position then
        return true
      end
    end
    if parent:type() == "unary_expression" then
      return text(env, parent):sub(1, 1) == "#"
    end
    if parent:type() ~= "bracket_index_expression" or parent:field("table")[1] ~= n then
      return false
    end
    local key = parent:field("field")[1]
    return key ~= nil and string_of(env, key) == nil and not is_written(outermost(n))
  end

  local whole = outermost(n)
  if is_written(whole) then
    return false
  end
  local into = called_with(env, whole, 1)
  if into == "table.insert" or into == "tinsert" then
    return false
  end
  -- `local x = t`: the uses of `x` tell
  if whole == n and parent:type() == "expression_list" then
    local assign = parent:parent()
    if assign and assign:type() == "assignment_statement" then
      return false
    end
  end
  return true
end

---Not inside a `register*`/`unregister*` function, and the name it starts from is not a parameter there.
---@param env Lib.Patterns.Detect.FileEnv
---@param n Lib.Patterns.Detect.Node
---@return boolean
local function counts(env, n)
  local base = n
  while ACCESS_TYPES[base:type()] do
    base = base:field("table")[1]
  end
  local name = base:type() == "identifier" and text(env, base) or nil
  local up = n:parent()
  while up do
    if FUNCTION_TYPES[up:type()] then
      if detectors.is_registering(detectors.name_of(env.src, up)) then
        return false
      end
      local params = up:field("parameters")[1]
      if name and params then
        for i = 0, params:named_child_count() - 1 do
          if text(env, params:named_child(i)) == name then
            return false
          end
        end
      end
    end
    up = up:parent()
  end
  return true
end

---The first line of the file that reads each of the wanted tables.
---@param env Lib.Patterns.Detect.FileEnv
---@param wanted table  # `{ target = Target, line? = integer }[]`
local function find_reads(env, wanted)
  local open = #wanted
  detectors.walk(env.root, function(n)
    if open == 0 then
      return false
    end
    local t = n:type()
    if
      t ~= "identifier"
      and t ~= "dot_index_expression"
      and t ~= "bracket_index_expression"
      and t ~= "function_call"
    then
      return
    end
    local parent = n:parent()
    -- a name that is no use of a table: a field, a declaration, the target of a write
    if not parent or is_name_only(n, parent) then
      return
    end
    local targets = resolve(env, n)
    for _, w in ipairs(wanted) do
      for _, target in ipairs(targets) do
        if
          not w.line
          and target.mod == w.target.mod
          and target.path == w.target.path
          and reads(env, n, target.path == "")
          and counts(env, n)
        then
          w.line = (n:range()) + 1
          open = open - 1
        end
      end
    end
  end)
end

---The tables the write-only registries of one file stand for.
---@param env Lib.Patterns.Detect.FileEnv
---@param findings Lib.Patterns.Detect.Finding[]  # of that file
---@return table[]  # `{ finding, target, tbl }`
local function targets_of(env, findings)
  local out = {}
  local ctx = detectors.context(env.src, env.root)
  for _, write in ipairs(detectors.registry_writes(ctx)) do
    for _, finding in ipairs(findings) do
      if finding.reason == write.reason and finding.line == (write.fn.node:range()) + 1 then
        -- `handlers[event][id] = fn` writes into `handlers`
        local base = write.tbl_node
        while base:type() == "bracket_index_expression" do
          local key = base:field("field")[1]
          if key and string_of(env, key) then
            break
          end
          base = base:field("table")[1]
        end
        for _, target in ipairs(resolve(env, base)) do
          out[#out + 1] = { finding = finding, target = target, tbl = write.tbl }
        end
      end
    end
  end
  return out
end

---The spellings of the target's module to look for in the source of a reader: as the string of a
---`require`, so that a short name does not match every file.
---@param target Lib.Patterns.Detect.Target
---@param names table<string, string>  # file -> module name
---@return string[]
local function spellings(target, names)
  local name = target.mod:sub(1, 1) == "=" and target.mod:sub(2) or names[target.mod]
  if not name or name == "" then
    return {}
  end
  local slashed = (name:gsub("%.", "/"))
  return { '"' .. name .. '"', "'" .. name .. "'", '"' .. slashed .. '"', "'" .. slashed .. "'" }
end

---Connect the write-only registry findings of a tree with their readers in other files. A finding with a
---reader goes up to confidence 0.9 and names the place: `reader = { path, line }`.
---@param plan Lib.Patterns.Detect.Plan
---@param files { full: string, rel: string }[]  # the Lua files of the tree
---@param findings Lib.Patterns.Detect.Finding[]
---@param with_tree fun(src: string, fn: fun(root: Lib.Patterns.Detect.Node))  # parses and calls `fn`
function M.run(plan, files, findings, with_tree)
  local pending = {} ---@type table<string, Lib.Patterns.Detect.Finding[]>
  local any = false
  for _, f in ipairs(findings) do
    if f.pattern == "registry" and not f.uses_lib and f.confidence < 0.9 then
      pending[f.path] = pending[f.path] or {}
      table.insert(pending[f.path], f)
      any = true
    end
  end
  if not any then
    return
  end

  files = vim.list_slice(files)
  table.sort(files, function(a, b)
    return a.rel < b.rel
  end)

  local index, names = {}, {}
  for _, file in ipairs(files) do
    local name = module_name(plan.root, file.rel)
    names[file.rel] = name
    -- `x.lua` goes before `x/init.lua`, as `require` takes them
    if not index[name] or not file.rel:match("init%.lua$") then
      index[name] = file.rel
    end
  end

  ---@param file { full: string, rel: string }
  ---@return string?
  local function source(file)
    detectors.tick()
    local st = vim.uv.fs_stat(file.full)
    if not st or st.size > plan.max_bytes then
      return nil
    end
    local f = io.open(file.full, "rb")
    if not f then
      return nil
    end
    local src = f:read("*a")
    f:close()
    return src
  end

  -- what the writers write into
  local wanted = {}
  for _, file in ipairs(files) do
    local own = pending[file.rel]
    local src = own and source(file)
    if src then
      with_tree(src, function(root)
        for _, entry in ipairs(targets_of(env_of(src, root, file.rel, index), own)) do
          entry.writer = file.rel
          wanted[#wanted + 1] = entry
        end
      end)
    end
  end
  if #wanted == 0 then
    return
  end

  -- who reads it: files that name the module, and the module itself when the writer is another file
  local open = #wanted
  for _, file in ipairs(files) do
    if open == 0 then
      break
    end
    local src = source(file)
    local here = {}
    if src then
      for _, w in ipairs(wanted) do
        if not w.finding.reader and w.writer ~= file.rel then
          local named = w.target.mod == file.rel
          for _, spelling in ipairs(spellings(w.target, names)) do
            named = named or src:find(spelling, 1, true) ~= nil
          end
          if named then
            here[#here + 1] = { entry = w, target = w.target }
          end
        end
      end
    end
    if src and #here > 0 then
      with_tree(src, function(root)
        find_reads(env_of(src, root, file.rel, index), here)
      end)
      for _, w in ipairs(here) do
        local finding = w.entry.finding
        if w.line and not finding.reader then
          -- every entry of this finding is done with it (one finding may stand for more than one table)
          for _, other in ipairs(wanted) do
            open = open - (other.finding == finding and 1 or 0)
          end
          finding.confidence = 0.9
          finding.reader = { path = file.rel, line = w.line }
          finding.reason = ("`%s` stores into `%s`, `%s:%d` reads it"):format(
            finding.symbol,
            w.entry.tbl,
            file.rel,
            w.line
          )
        end
      end
    end
  end
end

return M
