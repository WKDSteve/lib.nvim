---@module 'lib.nvim.patterns.detect.detectors'
--- The structural detectors behind `lib.nvim.patterns.detect`: one function per pattern, each reads the
--- Tree-sitter tree of ONE Lua file and returns findings. The signals are the "Detection signals" table of
--- docs/patterns.md (Structure, Not this pattern); this file is their executable form.
---
--- A detector never throws on odd code: an unexpected node shape is just "no finding".

local M = {}

---A Tree-sitter node, as far as the detectors use it (LuaLS has no Neovim runtime types in the repo's
---own check, so the shape is spelled out).
---@class Lib.Patterns.Detect.Node
---@field type fun(self: Lib.Patterns.Detect.Node): string
---@field named fun(self: Lib.Patterns.Detect.Node): boolean
---@field field fun(self: Lib.Patterns.Detect.Node, name: string): Lib.Patterns.Detect.Node[]
---@field parent fun(self: Lib.Patterns.Detect.Node): Lib.Patterns.Detect.Node?
---@field child fun(self: Lib.Patterns.Detect.Node, i: integer): Lib.Patterns.Detect.Node
---@field child_count fun(self: Lib.Patterns.Detect.Node): integer
---@field named_child fun(self: Lib.Patterns.Detect.Node, i: integer): Lib.Patterns.Detect.Node
---@field named_child_count fun(self: Lib.Patterns.Detect.Node): integer
---@field range fun(self: Lib.Patterns.Detect.Node): integer, integer, integer, integer
---@field id fun(self: Lib.Patterns.Detect.Node): string
---@field end_ fun(self: Lib.Patterns.Detect.Node): integer, integer, integer
---@field start fun(self: Lib.Patterns.Detect.Node): integer, integer, integer

---@class Lib.Patterns.Detect.Ctx
---@field src string
---@field root Lib.Patterns.Detect.Node
---@field file_locals table<string, true>  # names declared with `local` anywhere in the file (no parameters)
---@field funcs Lib.Patterns.Detect.Func[]  # a nested function before the one around it, siblings in file order

---@class Lib.Patterns.Detect.Func
---@field node Lib.Patterns.Detect.Node
---@field name string  # last segment of the declared name, "" for an anonymous function
---@field symbol string  # the name, for an anonymous function that of the nearest named one around it
---@field declared table<string, true>  # parameters and locals declared inside (nested functions included)

---@class Lib.Patterns.Detect.Hit
---@field pattern string
---@field line integer
---@field confidence number
---@field reason string
---@field variant? string
---@field symbol? string

local FUNCTION_TYPES = { function_declaration = true, function_definition = true }

---@param ctx Lib.Patterns.Detect.Ctx
---@param n Lib.Patterns.Detect.Node
---@return string
local function text(ctx, n)
  return vim.treesitter.get_node_text(n, ctx.src)
end

---Set by a scan in steps while one of its slices runs: it yields the scan's coroutine when the slice has had
---its time. `nil` for every other caller, so a plain scan is never interrupted.
---@type fun()|nil
local pause

---@param fn fun()|nil
function M.set_pause(fn)
  pause = fn
end

---A point at which a scan in steps may hand the editor its turn.
function M.tick()
  if pause then
    pause()
  end
end

---Depth-first, pre-order; `visit` returns `false` to skip the children of that node.
---Every analysis of a tree runs through here, which is what makes a scan interruptible inside one file.
---@param n Lib.Patterns.Detect.Node
---@param visit fun(n: Lib.Patterns.Detect.Node): boolean?
local function walk(n, visit)
  if pause then
    pause()
  end
  if visit(n) == false then
    return
  end
  for i = 0, n:named_child_count() - 1 do
    walk(n:named_child(i), visit)
  end
end

M.walk = walk

---`walk`, without the functions nested in `node` that already carry a finding of their own (`claimed`, by
---node id): what they hold is their evidence, not that of the function around them.
---@param node Lib.Patterns.Detect.Node
---@param claimed table<string, true>
---@param visit fun(n: Lib.Patterns.Detect.Node): boolean?
local function walk_unclaimed(node, claimed, visit)
  walk(node, function(n)
    if FUNCTION_TYPES[n:type()] and n ~= node and claimed[n:id()] then
      return false
    end
    return visit(n)
  end)
end

---The operator token of a binary expression.
---@param n Lib.Patterns.Detect.Node
---@return string?
local function op_of(n)
  for i = 0, n:child_count() - 1 do
    local c = n:child(i)
    if not c:named() then
      return c:type()
    end
  end
end

---@param s string
---@return string
local function last_segment(s)
  return s:match("([%w_]+)%s*$") or s
end

---@param s string
---@return string?
local function root_name(s)
  return s:match("^[%w_]+")
end

---@param n Lib.Patterns.Detect.Node
---@return integer  # 1-based line
local function line_of(n)
  return (n:range()) + 1
end

local function is_literal(n)
  local t = n:type()
  return t == "string" or t == "number" or t == "true" or t == "false" or t == "nil"
end

---@param ctx Lib.Patterns.Detect.Ctx
---@param n Lib.Patterns.Detect.Node
---@return string?  # the value of a plain string literal
local function string_value(ctx, n)
  if n:type() ~= "string" then
    return nil
  end
  local content = n:field("content")[1]
  return content and text(ctx, content) or ""
end

---Names declared by `local` statements inside `node`, and by its parameter lists when `with_params`.
---@param ctx Lib.Patterns.Detect.Ctx
---@param node Lib.Patterns.Detect.Node
---@param with_params? boolean
---@return table<string, true>
local function declared_names(ctx, node, with_params)
  local out = {}
  walk(node, function(n)
    local t = n:type()
    if t == "parameters" then
      if not with_params then
        return false
      end
      for i = 0, n:named_child_count() - 1 do
        local c = n:named_child(i)
        if c:type() == "identifier" then
          out[text(ctx, c)] = true
        end
      end
    elseif t == "variable_declaration" then
      -- with a value: an assignment around the names; without (`local x`): the names themselves
      local list = n:named_child(0)
      if list and list:type() == "assignment_statement" then
        list = list:named_child(0)
      end
      if list and list:type() == "variable_list" then
        for i = 0, list:named_child_count() - 1 do
          local c = list:named_child(i)
          if c:type() == "identifier" then
            out[text(ctx, c)] = true
          end
        end
      end
    elseif t == "function_declaration" then
      local nm = n:field("name")[1]
      if nm and nm:type() == "identifier" and text(ctx, n):sub(1, 5) == "local" then
        out[text(ctx, nm)] = true
      end
    end
  end)
  return out
end

---@param ctx Lib.Patterns.Detect.Ctx
---@param f Lib.Patterns.Detect.Node
---@return string
local function function_name(ctx, f)
  if f:type() == "function_declaration" then
    local nm = f:field("name")[1]
    return nm and last_segment(text(ctx, nm)) or ""
  end
  local p = f:parent()
  if p and p:type() == "field" then
    local nm = p:field("name")[1]
    return nm and text(ctx, nm) or ""
  end
  if p and p:type() == "expression_list" then
    local a = p:parent()
    if a and a:type() == "assignment_statement" then
      local list = a:named_child(0)
      local target = list and list:named_child(0)
      return target and last_segment(text(ctx, target)) or ""
    end
  end
  return ""
end

---The declared name of a function node, "" for an anonymous one.
---@param src string
---@param node Lib.Patterns.Detect.Node
---@return string
function M.name_of(src, node)
  return function_name({ src = src, root = node, file_locals = {}, funcs = {} }, node)
end

---Parse-time facts shared by all detectors of one file.
---@param src string
---@param root Lib.Patterns.Detect.Node
---@return Lib.Patterns.Detect.Ctx
function M.context(src, root)
  ---@type Lib.Patterns.Detect.Ctx
  local ctx = { src = src, root = root, file_locals = {}, funcs = {} }
  ctx.file_locals = declared_names(ctx, root)
  walk(root, function(n)
    if FUNCTION_TYPES[n:type()] then
      local name = function_name(ctx, n)
      local symbol, up = name, n:parent()
      while symbol == "" and up do
        symbol = FUNCTION_TYPES[up:type()] and function_name(ctx, up) or ""
        up = up:parent()
      end
      ctx.funcs[#ctx.funcs + 1] = {
        node = n,
        name = name,
        symbol = symbol,
        declared = declared_names(ctx, n, true),
      }
    end
  end)
  -- by the end of the function: a finding belongs to the innermost function that holds it, so that one is asked first
  table.sort(ctx.funcs, function(a, b)
    return select(3, a.node:end_()) < select(3, b.node:end_())
  end)
  return ctx
end

---A call in a function body, decomposed.
---@class Lib.Patterns.Detect.Call
---@field node Lib.Patterns.Detect.Node
---@field name string   # text of the called expression (`table.insert`, `timer:start`)
---@field recv? string  # method calls: text of the receiver
---@field method? string
---@field args Lib.Patterns.Detect.Node[]

---@param ctx Lib.Patterns.Detect.Ctx
---@param node Lib.Patterns.Detect.Node
---@param claimed? table<string, true>  # nested functions to leave out, see `walk_unclaimed`
---@return Lib.Patterns.Detect.Call[]
local function calls_in(ctx, node, claimed)
  local out = {}
  walk_unclaimed(node, claimed or {}, function(n)
    if n:type() == "function_call" then
      local nm = n:field("name")[1]
      local ar = n:field("arguments")[1]
      if nm then
        local call = { node = n, name = text(ctx, nm), args = {} }
        if nm:type() == "method_index_expression" then
          local r, m = nm:field("table")[1], nm:field("method")[1]
          call.recv, call.method = r and text(ctx, r), m and text(ctx, m)
        end
        if ar then
          for i = 0, ar:named_child_count() - 1 do
            call.args[#call.args + 1] = ar:named_child(i)
          end
        end
        out[#out + 1] = call
      end
    end
  end)
  return out
end

---`T[key] = value` / `T.k = value` targets of assignment statements inside `node`.
---@param node Lib.Patterns.Detect.Node
---@param claimed? table<string, true>  # nested functions to leave out, see `walk_unclaimed`
---@return Lib.Patterns.Detect.Node[]  # the assignment statements
local function assignments_in(node, claimed)
  local out = {}
  walk_unclaimed(node, claimed or {}, function(n)
    if n:type() == "assignment_statement" then
      out[#out + 1] = n
    end
  end)
  return out
end

---Assignment statements of `node` itself, not those of functions nested in it.
---@param node Lib.Patterns.Detect.Node
---@return Lib.Patterns.Detect.Node[]
local function own_assignments(node)
  local out = {}
  walk(node, function(n)
    if FUNCTION_TYPES[n:type()] and n ~= node then
      return false
    end
    if n:type() == "assignment_statement" then
      out[#out + 1] = n
    end
  end)
  return out
end

---Does the table named by `root` live longer than one call of `f`?
---@param ctx Lib.Patterns.Detect.Ctx
---@param fn Lib.Patterns.Detect.Func
---@param tbl string  # text of the table expression
---@return boolean
local function persistent_table(ctx, fn, tbl)
  local root = root_name(tbl)
  if not root or fn.declared[root] then
    return false
  end
  return root == "self" or ctx.file_locals[root] == true
end

---Texts of the tables a function writes into with a dynamic key: `T[k] = v`, `table.insert(T, v)`.
---@param ctx Lib.Patterns.Detect.Ctx
---@param fn Lib.Patterns.Detect.Func
---@return { tbl: string, tbl_node: Lib.Patterns.Detect.Node }[]
local function dynamic_writes(ctx, fn)
  local out = {}
  for _, a in ipairs(assignments_in(fn.node)) do
    local list = a:named_child(0)
    for i = 0, list:named_child_count() - 1 do
      local target = list:named_child(i)
      if target:type() == "bracket_index_expression" then
        local key = target:field("field")[1]
        local tbl = target:field("table")[1]
        if key and tbl and not is_literal(key) then
          out[#out + 1] = { tbl = text(ctx, tbl), tbl_node = tbl }
        end
      end
    end
  end
  for _, c in ipairs(calls_in(ctx, fn.node)) do
    if (c.name == "table.insert" or c.name == "tinsert") and c.args[1] then
      out[#out + 1] = { tbl = text(ctx, c.args[1]), tbl_node = c.args[1] }
    end
  end
  return out
end

---Is `tbl` mentioned in a function other than `skip`, where `accept(fn)` allows it?
---@param ctx Lib.Patterns.Detect.Ctx
---@param tbl string
---@param accept fun(fn: Lib.Patterns.Detect.Func): boolean
---@return boolean
local function mentioned_elsewhere(ctx, tbl, accept)
  for _, other in ipairs(ctx.funcs) do
    if accept(other) then
      local found = false
      walk(other.node, function(n)
        if found then
          return false
        end
        local t = n:type()
        if (t == "identifier" or t == "dot_index_expression") and text(ctx, n) == tbl then
          found = true
        end
      end)
      if found then
        return true
      end
    end
  end
  return false
end

---Is the table a weak-keyed bookkeeping table (`__mode`), declared at chunk level?
---@param ctx Lib.Patterns.Detect.Ctx
---@param tbl string
---@return boolean
local function weak_table(ctx, tbl)
  local root = root_name(tbl)
  if not root then
    return false
  end
  for i = 0, ctx.root:named_child_count() - 1 do
    local top = ctx.root:named_child(i)
    if top:type() == "variable_declaration" then
      local list = top:named_child(0) and top:named_child(0):named_child(0)
      if list and text(ctx, list) == root and text(ctx, top):find("__mode", 1, true) then
        return true
      end
    end
  end
  return false
end

local REGISTER_NAME = "^register"
local UNREGISTER_NAME = "^unregister"

---A function that writes a registry: what it reads is bookkeeping, not a use of the registry.
---@param name string
---@return boolean
function M.is_registering(name)
  return name:match(REGISTER_NAME) ~= nil or name:match(UNREGISTER_NAME) ~= nil
end

---@class Lib.Patterns.Detect.RegistryWrite
---@field fn Lib.Patterns.Detect.Func
---@field tbl string                          # text of the table that is written into
---@field tbl_node Lib.Patterns.Detect.Node
---@field read boolean                        # another function of the file reads it
---@field reason string

---The tables the `register*` functions of a file write into, each once.
---@param ctx Lib.Patterns.Detect.Ctx
---@return Lib.Patterns.Detect.RegistryWrite[]
function M.registry_writes(ctx)
  local out, seen = {}, {}
  for _, fn in ipairs(ctx.funcs) do
    if fn.name:match(REGISTER_NAME) then
      for _, w in ipairs(dynamic_writes(ctx, fn)) do
        local tbl = w.tbl
        if not seen[tbl] and persistent_table(ctx, fn, tbl) and not weak_table(ctx, tbl) then
          seen[tbl] = true
          local read = mentioned_elsewhere(ctx, tbl, function(o)
            return o.node ~= fn.node and not M.is_registering(o.name)
          end)
          out[#out + 1] = {
            fn = fn,
            tbl = tbl,
            tbl_node = w.tbl_node,
            read = read,
            reason = read
                and ("`%s` stores into `%s`, another function reads it"):format(fn.name, tbl)
              or ("`%s` stores into `%s`; nothing reads it in this file"):format(fn.name, tbl),
          }
        end
      end
    end
  end
  return out
end

---registry: `register*` stores into a table that outlives the call, a second function reads it.
---@param ctx Lib.Patterns.Detect.Ctx
---@return Lib.Patterns.Detect.Hit[]
function M.registry(ctx)
  local hits = {}
  for _, w in ipairs(M.registry_writes(ctx)) do
    hits[#hits + 1] = {
      pattern = "registry",
      line = line_of(w.fn.node),
      confidence = w.read and 0.9 or 0.6,
      symbol = w.fn.name,
      reason = w.reason,
    }
  end
  return hits
end

local SUBSCRIBE_NAME = {
  on = true,
  once = true,
  subscribe = true,
  listen = true,
  add_listener = true,
  add_handler = true,
  on_event = true,
}
local EMIT_NAME = {
  emit = true,
  fire = true,
  publish = true,
  dispatch = true,
  trigger = true,
  notify = true,
  broadcast = true,
}

---event_bus: `on` appends a handler to a list kept per topic, `emit` walks that list.
---@param ctx Lib.Patterns.Detect.Ctx
---@return Lib.Patterns.Detect.Hit[]
function M.event_bus(ctx)
  local hits, seen = {}, {}
  for _, fn in ipairs(ctx.funcs) do
    if SUBSCRIBE_NAME[fn.name] then
      -- a list per topic: the table being appended to is itself an element `A[topic]`
      local lists = {}
      for _, a in ipairs(assignments_in(fn.node)) do
        local list = a:named_child(0)
        for i = 0, list:named_child_count() - 1 do
          local target = list:named_child(i)
          local inner = target:type() == "bracket_index_expression" and target:field("table")[1]
          if inner and inner:type() == "bracket_index_expression" then
            local key = inner:field("field")[1]
            local base = inner:field("table")[1]
            if key and base and not is_literal(key) then
              lists[#lists + 1] = text(ctx, base)
            end
          end
        end
      end
      for _, c in ipairs(calls_in(ctx, fn.node)) do
        local first = c.args[1]
        if c.name == "table.insert" and first and first:type() == "bracket_index_expression" then
          local key, base = first:field("field")[1], first:field("table")[1]
          if key and base and not is_literal(key) then
            lists[#lists + 1] = text(ctx, base)
          end
        end
      end
      for _, tbl in ipairs(lists) do
        if not seen[tbl] and persistent_table(ctx, fn, tbl) then
          seen[tbl] = true
          local emitted = mentioned_elsewhere(ctx, tbl, function(o)
            return o.node ~= fn.node and EMIT_NAME[o.name] == true
          end)
          hits[#hits + 1] = {
            pattern = "event_bus",
            line = line_of(fn.node),
            confidence = emitted and 0.9 or 0.5,
            symbol = fn.name,
            reason = emitted
                and ("`%s` appends to `%s[topic]`, an emitter walks it"):format(fn.name, tbl)
              or ("`%s` appends to `%s[topic]`; no emit/fire in this file (fire side elsewhere?)"):format(
                fn.name,
                tbl
              ),
          }
        end
      end
    end
  end
  return hits
end

---A receiver that was made in this very function by `new_timer()` is a one-shot timer, not a kept one.
---@param ctx Lib.Patterns.Detect.Ctx
---@param fn Lib.Patterns.Detect.Func
---@param recv string
---@return boolean
local function one_shot_timer(ctx, fn, recv)
  local made = false
  walk(fn.node, function(n)
    if n:type() == "variable_declaration" then
      local t = text(ctx, n)
      -- only `local t = ...new_timer()`: an assignment to a name from outside is a kept timer
      local name, rhs = t:match("^local%s+([%w_]+)%s*=%s*(.*)$")
      if name == recv and rhs and rhs:find("new_timer", 1, true) then
        made = true
      end
    end
  end)
  return made
end

---Is `name` compared with `==` or `~=` somewhere in `node`? (A generation counter is checked for being
---current; a retry counter is checked against a maximum, with `<` or `>=`.)
---@param ctx Lib.Patterns.Detect.Ctx
---@param node Lib.Patterns.Detect.Node
---@param name string
---@return boolean
local function compared_for_equality(ctx, node, name)
  local found = false
  walk(node, function(n)
    if not found and n:type() == "binary_expression" then
      local op = op_of(n)
      if op == "==" or op == "~=" then
        local l, r = n:field("left")[1], n:field("right")[1]
        if (l and text(ctx, l) == name) or (r and text(ctx, r) == name) then
          found = true
        end
      end
    end
  end)
  return found
end

---debounce (trailing timer, generation counter) and throttle (timestamp compare).
---@param ctx Lib.Patterns.Detect.Ctx
---@return Lib.Patterns.Detect.Hit[]
function M.debounce(ctx)
  local hits, claimed = {}, {}
  for _, fn in ipairs(ctx.funcs) do
    local calls = calls_in(ctx, fn.node, claimed)
    local stops = {}
    for _, c in ipairs(calls) do
      if c.method == "stop" or c.method == "close" then
        stops[#stops + 1] = c.recv
      end
    end
    local done = false
    for _, c in ipairs(calls) do
      -- `timer:start(ms, 0, cb)`: delay without repeat. A repeat interval is a poll, not a debounce.
      if not done and c.method == "start" and c.args[2] and text(ctx, c.args[2]) == "0" then
        local persistent = false
        for _, s in ipairs(stops) do
          if s and not one_shot_timer(ctx, fn, s) then
            persistent = true
          end
        end
        if persistent then
          done = true
          claimed[fn.node:id()] = true
          hits[#hits + 1] = {
            pattern = "debounce",
            variant = "trailing",
            line = line_of(c.node),
            confidence = 0.9,
            symbol = fn.symbol,
            reason = ("`%s` restarts a kept timer (`%s:start(ms, 0, …)` after a stop/close)"):format(
              fn.symbol ~= "" and fn.symbol or "function",
              c.recv or "?"
            ),
          }
        end
      end
    end
    if not done then
      -- vim.defer_fn + a generation counter that a newer call bumps and the callback compares
      local defers = false
      for _, c in ipairs(calls) do
        if c.name:find("defer_fn", 1, true) then
          defers = true
        end
      end
      if defers then
        for _, a in ipairs(assignments_in(fn.node, claimed)) do
          local list, vals = a:named_child(0), a:named_child(1)
          local target = list and list:named_child(0)
          local value = vals and vals:named_child(0)
          if target and value and value:type() == "binary_expression" and op_of(value) == "+" then
            local tt = text(ctx, target)
            if
              text(ctx, value:field("left")[1]) == tt
              and persistent_table(ctx, fn, tt)
              and compared_for_equality(ctx, fn.node, tt)
            then
              claimed[fn.node:id()] = true
              hits[#hits + 1] = {
                pattern = "debounce",
                variant = "generation",
                line = line_of(a),
                confidence = 0.75,
                symbol = fn.symbol,
                reason = ("`%s` bumps `%s` and defers: a generation counter drops superseded calls"):format(
                  fn.symbol ~= "" and fn.symbol or "function",
                  tt
                ),
              }
              break
            end
          end
        end
      end
    end
  end
  -- throttle: `now - last < ms`, once per enclosing function
  local throttled = {}
  walk(ctx.root, function(n)
    if n:type() == "binary_expression" then
      local op = op_of(n)
      local left = n:field("left")[1]
      if (op == "<" or op == "<=" or op == ">=" or op == ">") and left then
        if left:type() == "binary_expression" and op_of(left) == "-" then
          local a, b =
            text(ctx, left:field("left")[1]):lower(), text(ctx, left:field("right")[1]):lower()
          -- the comparison (maybe under and/or/not) must be the condition of an `if`
          local in_if = false
          ---@type Lib.Patterns.Detect.Node
          local up = n
          while true do
            local par = up:parent()
            if not par then
              break
            end
            local pt = par:type()
            if
              pt == "binary_expression"
              or pt == "unary_expression"
              or pt == "parenthesized_expression"
            then
              up = par
            else
              in_if = pt == "if_statement" or pt == "elseif_statement"
              break
            end
          end
          local owner = n:parent()
          while owner and not FUNCTION_TYPES[owner:type()] do
            owner = owner:parent()
          end
          local owner_row = owner and (owner:range()) or -1
          if
            (a:find("now") or a:find("hrtime") or a:find("clock"))
            and b:find("last")
            and in_if
            and not throttled[owner_row]
          then
            throttled[owner_row] = true
            hits[#hits + 1] = {
              pattern = "debounce",
              variant = "throttle",
              line = line_of(n),
              confidence = 0.7,
              reason = ("`%s - %s` compared with an interval: calls closer than the interval are dropped"):format(
                a,
                b
              ),
            }
          end
        end
      end
    end
  end)
  return hits
end

local DELAY_WORDS = { "delay", "backoff", "wait", "interval", "timeout", "sleep", "ms" }
local ATTEMPT_WORDS = { "attempt", "retr", "tries" }

---@param s string
---@param words string[]
---@return boolean
local function has_word(s, words)
  s = s:lower()
  for _, w in ipairs(words) do
    if s:find(w, 1, true) then
      return true
    end
  end
  return false
end

---retry_backoff: a delay that grows in place (`delay = delay * 2`, `base * 2 ^ attempt`), plus an attempt
---counter compared with a bound or a scheduled next try.
---@param ctx Lib.Patterns.Detect.Ctx
---@return Lib.Patterns.Detect.Hit[]
function M.retry_backoff(ctx)
  local hits, claimed = {}, {}
  for _, fn in ipairs(ctx.funcs) do
    local growth
    for _, a in ipairs(assignments_in(fn.node, claimed)) do
      local list, vals = a:named_child(0), a:named_child(1)
      local target = list and list:named_child(0)
      if target and vals and not growth then
        local tt = text(ctx, target)
        walk(vals, function(n)
          if growth then
            return false
          end
          if n:type() == "binary_expression" then
            local op = op_of(n)
            local l, r = text(ctx, n:field("left")[1]), text(ctx, n:field("right")[1])
            if op == "*" and (l == tt or r == tt) and has_word(tt, DELAY_WORDS) then
              growth = a
            elseif op == "^" and has_word(r, ATTEMPT_WORDS) then
              growth = a
            end
          end
        end)
      end
    end
    if growth then
      local bounded, scheduled = false, false
      walk_unclaimed(fn.node, claimed, function(n)
        if n:type() == "binary_expression" then
          local op = op_of(n)
          if op == "<" or op == "<=" or op == ">" or op == ">=" or op == "==" then
            if
              has_word(text(ctx, n:field("left")[1]), ATTEMPT_WORDS)
              or has_word(text(ctx, n:field("right")[1]), ATTEMPT_WORDS)
            then
              bounded = true
            end
          end
        end
      end)
      for _, c in ipairs(calls_in(ctx, fn.node, claimed)) do
        if
          c.name:find("defer_fn", 1, true)
          or c.method == "start"
          or c.name:find("schedule", 1, true)
        then
          scheduled = true
        end
      end
      local named = has_word(text(ctx, fn.node), { "retry", "reconnect", "backoff" })
      local confidence
      if bounded and scheduled then
        confidence = 0.9
      elseif bounded then
        confidence = 0.8
      elseif scheduled and named then
        confidence = 0.7
      end
      if confidence then
        claimed[fn.node:id()] = true
        hits[#hits + 1] = {
          pattern = "retry_backoff",
          line = line_of(growth),
          confidence = confidence,
          symbol = fn.symbol,
          reason = ("a delay grows between tries%s%s"):format(
            bounded and ", attempts are compared with a bound" or "",
            scheduled and ", the next try is scheduled" or ""
          ),
        }
      end
    end
  end
  return hits
end

---@param name string
---@return boolean
local function state_like(name)
  return name:match("^state$") ~= nil
    or name:match("^phase$") ~= nil
    or name:match("^status$") ~= nil
    or name:match("^stage$") ~= nil
    or name:match("^mode$") ~= nil
    or name:match("_state$") ~= nil
    or name:match("_phase$") ~= nil
    or name:match("_status$") ~= nil
    or name:match("^state_") ~= nil
end

---state_machine: a state variable that takes several string values and either guards its transitions or
---indexes a handler table, or a table of `{ from, to }` rows.
---@param ctx Lib.Patterns.Detect.Ctx
---@return Lib.Patterns.Detect.Hit[]
function M.state_machine(ctx)
  local hits = {}
  ---@type table<string, { values: table<string, true>, nvalues: integer, sites: integer, line: integer, guards: integer, keyed: integer }>
  local vars = {}
  local function var(name)
    vars[name] = vars[name]
      or { values = {}, nvalues = 0, sites = 0, line = 0, guards = 0, keyed = 0 }
    return vars[name]
  end
  local function site(name, value, node)
    local v = var(name)
    if not v.values[value] then
      v.values[value] = true
      v.nvalues = v.nvalues + 1
    end
    v.sites = v.sites + 1
    if v.line == 0 then
      v.line = line_of(node)
    end
  end

  walk(ctx.root, function(n)
    local t = n:type()
    if t == "assignment_statement" then
      local list, vals = n:named_child(0), n:named_child(1)
      local target = list and list:named_child(0)
      local value = vals and vals:named_child(0)
      if
        target
        and value
        and (target:type() == "identifier" or target:type() == "dot_index_expression")
      then
        local name = last_segment(text(ctx, target))
        local s = state_like(name) and string_value(ctx, value)
        if s then
          site(name, s, n)
        end
      end
    elseif t == "field" then
      local nm, value = n:field("name")[1], n:field("value")[1]
      if nm and value and nm:type() == "identifier" then
        local name = text(ctx, nm)
        local s = state_like(name) and string_value(ctx, value)
        if s then
          site(name, s, n)
        end
      end
    elseif t == "bracket_index_expression" then
      local key = n:field("field")[1]
      local name = key
        and (key:type() == "identifier" or key:type() == "dot_index_expression")
        and last_segment(text(ctx, key))
      if name and state_like(name) then
        var(name).keyed = var(name).keyed + 1
      end
    elseif t == "if_statement" then
      local cond, body = n:field("condition")[1], n:field("consequence")[1]
      if cond and body then
        walk(cond, function(c)
          if c:type() == "binary_expression" and op_of(c) == "==" then
            local l, r = c:field("left")[1], c:field("right")[1]
            if l and r and r:type() == "string" then
              local name = last_segment(text(ctx, l))
              if state_like(name) then
                -- a transition: the branch assigns that same variable
                local assigns = false
                for _, a in ipairs(assignments_in(body)) do
                  local target = a:named_child(0) and a:named_child(0):named_child(0)
                  if target and last_segment(text(ctx, target)) == name then
                    assigns = true
                  end
                end
                if assigns then
                  var(name).guards = var(name).guards + 1
                end
              end
            end
          end
        end)
      end
    end
  end)

  for name, v in pairs(vars) do
    if v.sites >= 2 and v.nvalues >= 2 then
      -- a guarded transition is the real signal; an index by the variable alone is a weak one
      local confidence = 0.4
      if v.guards >= 1 then
        confidence = confidence + 0.35
      end
      if v.keyed >= 1 then
        confidence = confidence + 0.15
      end
      if v.nvalues >= 3 then
        confidence = confidence + 0.1
      end
      if confidence >= 0.55 then
        hits[#hits + 1] = {
          pattern = "state_machine",
          line = v.line,
          confidence = math.min(confidence, 0.95),
          symbol = name,
          reason = ("`%s` takes %d string values at %d places%s%s"):format(
            name,
            v.nvalues,
            v.sites,
            v.guards >= 1 and ", transitions are guarded by its current value" or "",
            v.keyed >= 1 and ", a table is indexed by it" or ""
          ),
        }
      end
    end
  end

  -- a table of rows `{ from = …, to = … }`
  walk(ctx.root, function(n)
    if n:type() == "table_constructor" then
      local rows = 0
      local has_event = false
      for i = 0, n:named_child_count() - 1 do
        local f = n:named_child(i)
        local v = f:type() == "field" and f:field("value")[1]
        if v and v:type() == "table_constructor" then
          local has_from, has_to = false, false
          for j = 0, v:named_child_count() - 1 do
            local inner = v:named_child(j)
            local nm = inner:type() == "field" and inner:field("name")[1]
            local key = nm and text(ctx, nm)
            if key == "from" then
              has_from = true
            elseif key == "to" then
              has_to = true
            elseif key == "event" or key == "on" or key == "trigger" or key == "action" then
              has_event = true
            end
          end
          if has_from and has_to then
            rows = rows + 1
          end
        end
      end
      if rows >= 2 then
        hits[#hits + 1] = {
          pattern = "state_machine",
          variant = "transitions",
          line = line_of(n),
          -- `{ from, event, to }` is a transition table; bare `{ from, to }` is just as often an edge list
          confidence = has_event and 0.9 or 0.5,
          reason = ("a table of %d `{ from, to }` rows%s"):format(
            rows,
            has_event and " with an event column" or " (could be an edge list, not transitions)"
          ),
        }
      end
    end
  end)
  return hits
end

---The names of the functions a file declares: `function M.a()`, `local function b()`, `c = function()`.
---@param ctx Lib.Patterns.Detect.Ctx
---@return table<string, true>
local function declared_functions(ctx)
  local out = {}
  walk(ctx.root, function(n)
    local t = n:type()
    if t == "function_declaration" then
      local nm = n:field("name")[1]
      if nm then
        out[text(ctx, nm)] = true
      end
    elseif t == "assignment_statement" then
      local list, vals = n:named_child(0), n:named_child(1)
      for i = 0, list:named_child_count() - 1 do
        local value = vals and vals:named_child(i)
        if value and value:type() == "function_definition" then
          out[text(ctx, list:named_child(i))] = true
        end
      end
    end
  end)
  return out
end

---How many functions a table constructor holds, when it holds nothing else and every one has a name.
---@param ctx Lib.Patterns.Detect.Ctx
---@param constructor Lib.Patterns.Detect.Node
---@param functions fun(): table<string, true>
---@return integer
local function function_fields(ctx, constructor, functions)
  local count = 0
  for i = 0, constructor:named_child_count() - 1 do
    local field = constructor:named_child(i)
    if field:type() ~= "comment" then
      local name, value = field:field("name")[1], field:field("value")[1]
      if not (name and value) then
        return 0 -- a positional entry: a list, such as a chain that is tried in order
      end
      local t = value:type()
      if
        t ~= "function_definition"
        and not (
          (t == "identifier" or t == "dot_index_expression") and functions()[text(ctx, value)]
        )
      then
        return 0
      end
      count = count + 1
    end
  end
  return count
end

---Is `key` the loop variable of `for key in pairs(tbl)`? Then the loop takes every entry, it chooses none.
---@param ctx Lib.Patterns.Detect.Ctx
---@param pick Lib.Patterns.Detect.Node
---@param tbl string
---@param key string
---@return boolean
local function loops_over(ctx, pick, tbl, key)
  local up = pick:parent()
  while up do
    if up:type() == "for_statement" then
      local clause = up:field("clause")[1]
      if clause and clause:type() == "for_generic_clause" then
        local names, values = clause:named_child(0), clause:named_child(1)
        local first = names and names:named_child(0)
        if
          first
          and text(ctx, first) == key
          and values
          and text(ctx, values):find("(" .. tbl .. ")", 1, true)
        then
          return true
        end
      end
    end
    up = up:parent()
  end
  return false
end

---Is the pick part of the condition of an `if`: `if T[k] then`, `if not (k and T[k]) then`?
---@param pick Lib.Patterns.Detect.Node
---@return boolean
local function in_condition(pick)
  local node, up = pick, pick:parent()
  while up do
    local t = up:type()
    if t == "if_statement" or t == "elseif_statement" then
      return up:field("condition")[1] == node
    end
    if t ~= "unary_expression" and t ~= "binary_expression" and t ~= "parenthesized_expression" then
      return false
    end
    node, up = up, up:parent()
  end
  return false
end

---The function (or the file) around a node.
---@param node Lib.Patterns.Detect.Node
---@return Lib.Patterns.Detect.Node
local function scope_of(node)
  local up = node:parent()
  while up and not FUNCTION_TYPES[up:type()] and up:parent() do
    up = up:parent()
  end
  return up or node
end

---What happens to a picked function.
---@param ctx Lib.Patterns.Detect.Ctx
---@param pick Lib.Patterns.Detect.Node  # `T[key]`
---@return "called"|"returned"|nil use
---@return boolean guarded  # there is a fallback, or a check for an unknown key
local function use_of(ctx, pick)
  -- `T[key]`, `(T[key] or other)`
  local expr, fallback = pick, false
  local up = expr:parent()
  while
    up
    and (up:type() == "parenthesized_expression" or up:type() == "binary_expression")
    and (up:type() ~= "binary_expression" or op_of(up) == "or")
  do
    fallback = fallback or up:type() == "binary_expression"
    expr, up = up, up:parent()
  end
  if not up then
    return nil, false
  end
  if up:type() == "function_call" and up:field("name")[1] == expr then
    return "called", fallback
  end
  if up:type() == "arguments" and up:named_child(0) == expr then
    local call = up:parent()
    local name = call and call:field("name")[1]
    if name and text(ctx, name) == "pcall" then
      return "called", fallback
    end
    return nil, false
  end
  if up:type() ~= "expression_list" then
    return nil, false
  end
  local holder = up:parent()
  if holder and holder:type() == "return_statement" then
    return "returned", fallback
  end
  if not holder or holder:type() ~= "assignment_statement" then
    return nil, false
  end
  local target = holder:named_child(0) and holder:named_child(0):named_child(0)
  if not target or target:type() ~= "identifier" then
    return nil, false
  end
  -- `local f = T[key]` ... `f(...)`
  local bound = text(ctx, target)
  local called, checked = false, false
  local from = select(3, holder:end_())
  walk(scope_of(holder), function(n)
    local t = n:type()
    if t == "function_call" and select(3, n:start()) >= from then
      local name, args = n:field("name")[1], n:field("arguments")[1]
      local callee = name and text(ctx, name)
      local first = args and args:named_child(0)
      if callee == bound or (callee == "pcall" and first and text(ctx, first) == bound) then
        called = true
      end
    elseif (t == "if_statement" or t == "elseif_statement") and select(3, n:start()) >= from then
      local condition = n:field("condition")[1]
      local words = condition and (" " .. text(ctx, condition) .. " ")
      if words and words:find("[^%w_%.]" .. bound .. "[^%w_%.]") then
        checked = true
      end
    end
  end)
  return called and "called" or nil, fallback or checked
end

---strategy: a table of named functions, one picked by a key known at run time.
---@param ctx Lib.Patterns.Detect.Ctx
---@return Lib.Patterns.Detect.Hit[]
function M.strategy(ctx)
  -- the declared names are only needed where a table holds a name, not a function written in place
  local declared ---@type table<string, true>?
  local function functions()
    declared = declared or declared_functions(ctx)
    return declared
  end

  -- the tables of functions, by the name they are bound to
  local tables = {} ---@type table<string, { node: Lib.Patterns.Detect.Node, count: integer }>
  local order = {}
  -- every `T[key]`, and the tables that grow by a dynamic key (those are registries)
  local picks, grown = {}, {}
  walk(ctx.root, function(n)
    local t = n:type()
    if t == "assignment_statement" then
      local list, vals = n:named_child(0), n:named_child(1)
      for i = 0, list:named_child_count() - 1 do
        local target, value = list:named_child(i), vals and vals:named_child(i)
        if
          value
          and value:type() == "table_constructor"
          and target:type() ~= "bracket_index_expression"
        then
          local count = function_fields(ctx, value, functions)
          if count >= 2 then
            local name = text(ctx, target)
            if not tables[name] then
              order[#order + 1] = name
            end
            tables[name] = { node = value, count = count }
          end
        end
      end
    elseif t == "bracket_index_expression" then
      local tbl, key = n:field("table")[1], n:field("field")[1]
      if tbl and key and not is_literal(key) then
        local name = text(ctx, tbl)
        if n:parent() and n:parent():type() == "variable_list" then
          grown[name] = true
        else
          picks[#picks + 1] = { node = n, tbl = name, key = key }
        end
      end
    end
  end)

  if #order == 0 or #picks == 0 then
    return {}
  end

  -- a key that names a state picks the behaviour of that state (the state pattern, not a strategy)
  local states = {}
  for _, hit in ipairs(M.state_machine(ctx)) do
    if hit.symbol then
      states[hit.symbol] = true
    end
  end

  local used = {} ---@type table<string, { use: string, guarded: boolean, key: string }>
  local asked = {} ---@type table<string, true>  # `T[key]` seen in the condition of an `if`
  for _, pick in ipairs(picks) do
    local name = pick.tbl
    local key = text(ctx, pick.key)
    local word = last_segment(key)
    if
      tables[name]
      and not grown[name]
      and not states[word]
      and not (state_like(word) and word ~= "mode")
      and not loops_over(ctx, pick.node, name, key)
    then
      if in_condition(pick.node) then
        asked[name .. "[" .. key] = true
      end
      local use, guarded = use_of(ctx, pick.node)
      local known = used[name]
      if use and (not known or (known.use == "returned" and use == "called")) then
        used[name] = { use = use, guarded = guarded, key = key }
      elseif use and known and use == known.use then
        known.guarded = known.guarded or guarded
      end
    end
  end

  local hits = {}
  for _, name in ipairs(order) do
    local found = used[name]
    if found then
      found.guarded = found.guarded or asked[name .. "[" .. found.key] == true
      local confidence = found.use == "returned" and 0.6 or (found.guarded and 0.85 or 0.75)
      hits[#hits + 1] = {
        pattern = "strategy",
        line = line_of(tables[name].node),
        confidence = confidence,
        symbol = name,
        reason = ("`%s` holds %d functions, `%s` picks one%s"):format(
          name,
          tables[name].count,
          found.key,
          found.use == "returned" and " and hands it on (called elsewhere)"
            or (found.guarded and " to call, unknown keys handled" or " to call")
        ),
      }
    end
  end
  return hits
end

local NOT_MEMO_NAME = {
  on = true,
  once = true,
  subscribe = true,
  listen = true,
  add_listener = true,
  add_handler = true,
}

---memoize: a function reads `C[key]`, computes on a miss, stores `C[key] = v` and hands the value back.
---@param ctx Lib.Patterns.Detect.Ctx
---@return Lib.Patterns.Detect.Hit[]
function M.memoize(ctx)
  local hits, seen = {}, {}
  for _, fn in ipairs(ctx.funcs) do
    if not fn.name:match(REGISTER_NAME) and not NOT_MEMO_NAME[fn.name] then
      -- what the function returns, as expression texts
      local returned = {}
      walk(fn.node, function(n)
        if FUNCTION_TYPES[n:type()] and n ~= fn.node then
          return false
        end
        if n:type() == "return_statement" then
          walk(n, function(e)
            returned[text(ctx, e)] = true
          end)
        end
      end)
      for _, a in ipairs(own_assignments(fn.node)) do
        local list, vals = a:named_child(0), a:named_child(1)
        local target = list and list:named_child(0)
        if target and target:type() == "bracket_index_expression" then
          local key, tbl = target:field("field")[1], target:field("table")[1]
          local tt = tbl and text(ctx, tbl)
          local full = text(ctx, target)
          if
            key
            and not is_literal(key)
            and tt
            and not seen[full]
            and persistent_table(ctx, fn, tt)
          then
            local rhs = vals and vals:named_child(0)
            local stored = rhs and text(ctx, rhs)
            -- an earlier read of the same slot: `local hit = C[k]` / `if C[k] then`
            local read_before, alias = false, nil
            walk(fn.node, function(n)
              if FUNCTION_TYPES[n:type()] and n ~= fn.node then
                return false
              end
              if n:type() == "bracket_index_expression" and text(ctx, n) == full then
                if n:start() < target:start() then
                  read_before = true
                  local p = n:parent()
                  local pp = p and p:parent()
                  local ppp = pp and pp:parent()
                  if ppp and ppp:type() == "variable_declaration" then
                    local nm = ppp:named_child(0) and ppp:named_child(0):named_child(0)
                    local first = nm and nm:named_child(0)
                    alias = first and text(ctx, first)
                  end
                end
              end
            end)
            -- the hit short-circuits: `if C[k] then return C[k] end` / `if hit then return hit end`
            local early = false
            walk(fn.node, function(n)
              if early or (FUNCTION_TYPES[n:type()] and n ~= fn.node) then
                return false
              end
              if n:type() == "if_statement" then
                local cond, body = n:field("condition")[1], n:field("consequence")[1]
                local ctext = cond and text(ctx, cond) or ""
                if
                  body
                  and (ctext:find(full, 1, true) or (alias and ctext:find(alias, 1, true)))
                  and text(ctx, body):find("return", 1, true)
                then
                  early = true
                end
              end
            end)
            -- `seen[k] = true` marks a key as done: a set, not a cache of computed values
            local is_set = stored == "true" or stored == "false" or stored == "nil"
            local handed_back = returned[full]
              or (stored and returned[stored])
              or (alias and returned[alias])
            if read_before and not is_set and handed_back and (early or returned[full]) then
              seen[full] = true
              local ttl = has_word(
                text(ctx, fn.node),
                { "_ttl", "ttl_", "ttl =", ".ttl", "expires", "changedtick" }
              )
              hits[#hits + 1] = {
                pattern = "memoize",
                variant = ttl and "ttl" or nil,
                line = line_of(fn.node),
                confidence = ttl and 0.9 or 0.85,
                symbol = fn.symbol,
                reason = ("reads `%s`, stores on a miss and returns the stored value%s"):format(
                  full,
                  ttl and " (expiry or version next to the value)" or ""
                ),
              }
            end
          end
        end
      end
    end
  end
  return hits
end

return M
