---@module 'lib.nvim.bindings.usercmd.composer.parse'
--- Dispatch: walk the tree with the invoked tokens, bind + coerce positional
--- args, build the handler context, and call `run`. Pure-ish: takes an injected
--- notifier so it stays headlessly testable.

local tree = require("lib.nvim.bindings.usercmd.composer.tree")
local argtypes = require("lib.nvim.bindings.usercmd.composer.argtypes")
local format = require("lib.nvim.bindings.usercmd.composer.format")
local flags = require("lib.nvim.bindings.usercmd.composer.flags")
local kv = require("lib.nvim.bindings.usercmd.composer.kv")
local quoted_tokens = require("lib.nvim.bindings.usercmd.composer.tokens")
local greedy = require("lib.nvim.bindings.usercmd.composer.greedy")

local M = {}

--- Resolve a route's `run` (function, or a module path returning a callable /
--- `{ run = fn }`) to a callable. Lazy `require` keeps feature modules unloaded
--- until their subcommand actually fires.
---
--- The second return value is nil whenever `run` was already a function (there
--- is nothing to fail); for a string path it carries the real reason a lookup
--- failed — a `require` error, or the loaded module having the wrong shape —
--- so callers that want to report *why* (dispatch's error message, check.lua's
--- pre-flight validation) don't have to redo the require themselves.
---@param run (fun(ctx): any)|string
---@return (fun(ctx): any)|nil fn
---@return string|nil err
function M.resolve_run(run)
  if type(run) == "function" then
    return run, nil
  end
  if type(run) == "string" then
    local ok, mod = pcall(require, run)
    if not ok then
      return nil, tostring(mod)
    end
    if type(mod) == "function" then
      return mod, nil
    end
    if type(mod) == "table" and type(mod.run) == "function" then
      return mod.run, nil
    end
    return nil, ("module '%s' loaded but is not callable and has no .run"):format(run)
  end
  return nil, nil
end

--- Auto-generated usage block for a verb (all invocations, one per line).
---@param cmd_name string
---@param root Lib.UserCmd.Composer.Node
---@return string
function M.usage(cmd_name, root)
  local lines = { ("Usage: :%s <subcommand> …"):format(cmd_name) }
  tree.each_route(root, function(route)
    local line = "  " .. format.invocation(cmd_name, route)
    if route.desc and route.desc ~= "" then
      line = line .. "  — " .. route.desc
    end
    lines[#lines + 1] = line
  end)
  return table.concat(lines, "\n")
end

---@internal
--- Bind leftover tokens to a route's arg schema, coercing each.
---@param route Lib.UserCmd.Composer.Route
---@param rest string[]
---@param join fun(from: integer): string  # `rest[from..]` as one text, for a `greedy` arg
---@return table<string, any>|nil args, any[]|nil pos, string[]|nil leftover, string|nil err
local function bind_args(route, rest, join)
  local specs = route.args or {}
  local args, pos = {}, {}
  local ri = 1
  for _, spec in ipairs(specs) do
    local raw = rest[ri]
    if raw == nil then
      if spec.optional then
        if spec.default ~= nil then
          args[spec.name] = spec.default
          pos[#pos + 1] = spec.default
        end
        -- omitted optional with no default: leave unset
      else
        return nil, nil, nil, ("missing required argument %s"):format(format.arg_token(spec))
      end
    else
      if spec.greedy then
        raw = join(ri)
      end
      local ok, value, verr = argtypes.validate(raw, spec)
      if not ok then
        return nil, nil, nil, ("argument %s: %s"):format(format.arg_token(spec), verr)
      end
      args[spec.name] = value
      pos[#pos + 1] = value
      ri = spec.greedy and #rest + 1 or ri + 1
    end
  end
  -- leftover tokens beyond the declared schema
  local leftover = {}
  for i = ri, #rest do
    leftover[#leftover + 1] = rest[i]
  end
  return args, pos, leftover, nil
end

---@internal
--- One value written as a token of the line, the way this verb reads it back.
---@param value string
---@param quotes boolean|nil
---@return string
local function written(value, quotes)
  if not quotes then
    return greedy.escape(value)
  end
  if
    value == ""
    or value:find("%s")
    or value:find("^[\"']")
    or value:find([=[\[\"'%s]]=])
    or value:find("\\$")
  then
    return '"' .. value:gsub('[\\"]', "\\%0") .. '"'
  end
  return value
end

---@internal
--- The calls a user probably meant when a `strict` route got more words than it has arguments: for each
--- argument in turn, that one takes all the extra words (with the blanks as typed). Only a call that reads
--- back as exactly those values and passes the argument checks is offered. Which argument has the blanks
--- cannot be known, so each is named.
---@param call Lib.UserCmd.Composer.Call
---@return string[] lines
local function suggestions(call)
  local specs, positionals = call.route.args or {}, call.positionals
  local extra = #positionals - #specs
  local quotes = call.spec.quotes == true
  local out = {}
  local head = call.opts.bang and (call.cmd_name .. "!") or call.cmd_name
  if call.opts.range == 2 then
    head = ("%d,%d%s"):format(call.opts.line1, call.opts.line2, head)
  elseif call.opts.range == 1 then
    head = call.opts.line2 .. head
  end

  for k, arg in ipairs(specs) do
    -- the positionals k .. k+extra become one, in the place of the first
    local at, merged = call.at(k), call.join(k, k + extra)
    local dropped = {}
    for i = k + 1, k + extra do
      dropped[call.at(i)] = true
    end
    local values = {}
    for i, value in ipairs(call.fargs) do
      if not dropped[i] then
        values[#values + 1] = i == at and merged or value
      end
    end

    local words = {}
    for i, value in ipairs(values) do
      words[i] = written(value, quotes)
    end
    local line = table.concat(words, " ")
    local read = quotes and (quoted_tokens.split_quoted(line)) or quoted_tokens.split_fargs(line)
    local back = #read == #values and not line:find("[\r\n]")
    for i = 1, back and #values or 0 do
      back = back and read[i].value == values[i]
    end

    if back then
      -- every argument of the suggested call has to pass its own check
      for i, one in ipairs(specs) do
        local value = i < k and positionals[i] or (i == k and merged or positionals[i + extra])
        local ran, valid = pcall(argtypes.validate, value, one)
        back = back and ran and valid
      end
    end
    if back and #out < 3 then
      out[#out + 1] = ("if {%s} has blanks: :%s %s"):format(arg.name, head, line)
    end
  end
  return out
end

---@internal
--- The error text for words a `strict` route has no argument for; nil when there is nothing to refuse (not
--- strict, no surplus, or the last argument takes them: `greedy`, `variadic`).
---@param call Lib.UserCmd.Composer.Call
---@return string|nil
local function surplus_error(call)
  local strict = call.route.strict
  if strict == nil then
    strict = call.spec.strict
  end
  local specs, positionals = call.route.args or {}, call.positionals
  local last = specs[#specs]
  if not strict or #positionals <= #specs or (last and (last.variadic or last.greedy)) then
    return nil
  end
  local words = {}
  for i = #specs + 1, #positionals do
    words[#words + 1] = ("'%s'"):format(positionals[i])
  end
  local lines = {
    ("unexpected argument%s: %s"):format(#words > 1 and "s" or "", table.concat(words, ", ")),
    format.invocation(call.cmd_name, call.route),
  }
  vim.list_extend(lines, suggestions(call))
  return table.concat(lines, "\n  ")
end

--- Report "this level has no handler": the help float when the notifier
--- offers one and takes over, otherwise the usage text exactly as before.
--- `notify.help` is optional (`composer/init.lua` supplies it, and it answers
--- false while the verb has not opted in), so a bare notifier -- every spec
--- that injects its own -- behaves as it always did.
---@param notify { error: fun(msg), info: fun(msg), help?: fun(tokens: string[], reason: string|nil, fallback: fun(), opts: table|nil): boolean }
---@param level "info"|"error"
---@param text string      # the notification text
---@param tokens string[]  # literal tokens that matched (the level to show)
---@param reason? string   # float title when the cause is an unknown token
---@param opts? table      # the command callback args: range and bang survive into the float
function M.show_usage(notify, level, text, tokens, reason, opts)
  local function fallback()
    notify[level](text)
  end
  if not (notify.help and notify.help(tokens, reason, fallback, opts)) then
    fallback()
  end
end

--- Handle one `:Verb …` invocation.
---@param cmd_name string
---@param spec Lib.UserCmd.Composer.Spec
---@param root Lib.UserCmd.Composer.Node
---@param opts Lib.UserCommand.Args   # nvim callback args
---@param notify { error: fun(msg), info: fun(msg), help?: fun(tokens: string[], reason: string|nil, fallback: fun(), opts: table|nil): boolean }
function M.dispatch(cmd_name, spec, root, opts, notify)
  local fargs = opts.fargs or {}
  local gaps ---@type string[]|nil  # the blanks before each token, as typed
  -- A verb that reads its quotes itself (`spec.quotes`) is validated on the
  -- tokens it will see: with Neovim's blank split `"x --dry" y` would bind the
  -- flag `--dry"`, and `"a"b` would count as one argument instead of two.
  if spec.quotes == true and type(opts.args) == "string" then
    fargs, gaps = {}, {}
    for i, part in ipairs((quoted_tokens.split_quoted(opts.args))) do
      fargs[i], gaps[i] = part.value, part.gap
    end
  end

  -- Bare `:Verb` (no tokens): an explicit spec.default always wins. Otherwise,
  -- if a `path = {}` root route is registered, fall through to the normal
  -- tree-walk/dispatch pipeline below -- tree.walk(root, {}) resolves to the
  -- root node itself, so a root route naturally handles bare invocation the
  -- same way it handles any other, enforcing its own required args/flags/kv
  -- instead of being silently skipped. Only when neither exists do we show
  -- the auto-generated usage listing.
  if #fargs == 0 then
    if spec.default then
      return spec.default(M.build_ctx({}, {}, {}, {}, {}, {}, opts))
    end
    if not root.route then
      M.show_usage(notify, "info", M.usage(cmd_name, root), {}, nil, opts)
      return
    end
  end

  local node, consumed = tree.walk(root, fargs)

  -- Bound before the guard, not after it: the narrowing has to land on a
  -- local for the rest of this function to see a plain `Route`.
  local route = node.route
  if not route then
    -- Either the first unmatched token is a bad subcommand, or a valid group
    -- prefix was given without a leaf. Point at the offending token.
    local bad = fargs[consumed + 1]
    local matched = { unpack(fargs, 1, consumed) }
    if bad then
      M.show_usage(
        notify,
        "error",
        ("unknown subcommand '%s'.\n%s"):format(bad, M.usage(cmd_name, root)),
        matched,
        ("unknown subcommand '%s'"):format(bad),
        opts
      )
    else
      M.show_usage(
        notify,
        "error",
        ("'%s' needs a subcommand.\n%s"):format(
          table.concat({ cmd_name, unpack(fargs, 1, consumed) }, " "),
          M.usage(cmd_name, root)
        ),
        matched,
        nil,
        opts
      )
    end
    return
  end

  -- `!` is one switch for the whole command: Neovim lets it through as soon as one route wants it. The
  -- others refuse it, as Neovim does for a command without `!`. With an explicit `spec.bang` it is the
  -- verb's own business.
  if opts.bang and spec.bang == nil and not route.bang then
    notify.error(("no ! allowed: :%s"):format(table.concat({ cmd_name, unpack(route.path) }, " ")))
    return
  end

  local rest = {}
  for i = consumed + 1, #fargs do
    rest[#rest + 1] = fargs[i]
  end

  -- `err` and the parsed tokens are mutually exclusive, but only the value
  -- can be narrowed -- checking both keeps the tail free of nil handling.
  local after_flags, flag_values, ferr, flag_index = flags.split(route, rest)
  if ferr or not after_flags then
    notify.error(
      ("%s\n  %s"):format(ferr or "could not parse flags", format.invocation(cmd_name, route))
    )
    return
  end

  local positionals, kv_values, kverr, kv_index = kv.split(route, after_flags)
  if kverr or not positionals then
    notify.error(
      ("%s\n  %s"):format(
        kverr or "could not parse key=value pairs",
        format.invocation(cmd_name, route)
      )
    )
    return
  end

  -- Where the i-th positional stood among the tokens (flags and key=value pairs are not positionals).
  local function at(i)
    local j = kv_index and kv_index[i] or i
    return consumed + (flag_index and flag_index[j] or j)
  end

  -- The positionals `from .. to` as one text, with the blanks as typed.
  local function join(from, to)
    gaps = gaps or greedy.gaps(opts.args, fargs)
    local parts = {}
    for i = from, to or #positionals do
      if i > from then
        parts[#parts + 1] = gaps and gaps[at(i)] or " "
      end
      parts[#parts + 1] = positionals[i]
    end
    return table.concat(parts)
  end

  -- Before the arguments are checked: with words too many, a check would complain about the first of
  -- them ("no session 'my'") instead of saying what is wrong with the line.
  local surplus = surplus_error({
    cmd_name = cmd_name,
    spec = spec,
    route = route,
    opts = opts,
    fargs = fargs,
    positionals = positionals,
    at = at,
    join = join,
  })
  if surplus then
    notify.error(surplus)
    return
  end

  local args, pos, leftover, err = bind_args(route, positionals, join)
  if err then
    local text = ("%s\n  %s"):format(err, format.invocation(cmd_name, route))
    -- A missing argument is "what comes next?": the help float answers that
    -- (the values of the enum, the hint of a free one). A value that was
    -- given but is wrong keeps the plain message.
    if err:find("^missing required argument") then
      M.show_usage(notify, "error", text, fargs, err, opts)
    else
      notify.error(text)
    end
    return
  end

  local run, run_err = M.resolve_run(route.run)
  if not run then
    local msg = ("route '%s' has no runnable handler"):format(table.concat(route.path, " "))
    if run_err then
      msg = msg .. ": " .. run_err
    end
    notify.error(msg)
    return
  end

  local ctx = M.build_ctx(args, pos, flag_values, kv_values, leftover, route.path, opts)

  local vok, verr = M.check_visual(route, spec, ctx)
  if not vok then
    notify.error(("%s\n  %s"):format(verr, format.invocation(cmd_name, route)))
    return
  end

  return run(ctx)
end

---@internal
--- Best-effort Visual-mode/column info for the range that was just given.
---
--- `vim.fn.visualmode()`/the `'<`/`'>` marks are NOT proof that the CURRENT
--- range invocation came from a Visual selection just now — they persist
--- from whichever Visual selection was last active, so a manually typed
--- `:5,10Verb` after an unrelated earlier visual selection would still
--- report that stale mode/columns. There is no reliable way in Neovim's API
--- to distinguish "this range came from leaving Visual mode" from "this
--- range happens to share lines with an old Visual selection" — callers
--- that need certainty should not treat `mode` as a guarantee.
---@return string|nil mode "v"|"V"|"\22", or nil if Visual mode was never used this session
---@return integer|nil col1 byte column of the '< mark
---@return integer|nil col2 byte column of the '> mark
local function visual_info()
  local mode = vim.fn.visualmode()
  if mode == "" then
    return nil, nil, nil
  end
  return mode, vim.fn.getpos("'<")[3], vim.fn.getpos("'>")[3]
end

--- Vim's raw `visualmode()` results mapped to the names routes declare.
---@type table<string, string>
local MODE_NAME = { v = "charwise", V = "linewise", ["\22"] = "blockwise" }

---@internal
--- Accept either spelling in a `visual` allowlist, so a route can say
--- `{ "blockwise" }` or `{ "\22" }` — the friendly name is what error
--- messages use.
---@param entry string
---@return string|nil canonical
local function canon_mode(entry)
  if MODE_NAME[entry] then
    return MODE_NAME[entry]
  end
  for _, name in pairs(MODE_NAME) do
    if entry == name then
      return name
    end
  end
  return nil
end

--- Enforce a route's `visual` allowlist, if it declares one.
---
--- Deliberately conservative, because `ctx.range.mode` is a hint rather than
--- proof (see `visual_info`): it only rejects when the `'<`/`'>` marks span
--- exactly the lines this invocation was given. A hand-typed `:5,10Verb` that
--- merely happens to follow some older Visual selection does not line up that
--- way, and is let through rather than refused on stale evidence. The trade is
--- deliberate — a missed rejection is harmless, a wrong one blocks real work.
---@param route Lib.UserCmd.Composer.Route
---@param spec Lib.UserCmd.Composer.Spec|nil
---@param ctx Lib.UserCmd.Composer.Ctx
---@return boolean ok
---@return string|nil err
function M.check_visual(route, spec, ctx)
  local allow = route.visual or (spec and spec.visual)
  if not allow or #allow == 0 then
    return true, nil
  end

  local r = ctx.range
  -- No range, or no Visual info to judge by: nothing to enforce.
  if (r.range or 0) == 0 or not r.mode then
    return true, nil
  end

  -- Only enforce when the marks actually describe THIS range.
  local ok_pos, m1 = pcall(function()
    return vim.fn.getpos("'<")[2]
  end)
  local ok_pos2, m2 = pcall(function()
    return vim.fn.getpos("'>")[2]
  end)
  if not (ok_pos and ok_pos2) or r.line1 ~= m1 or r.line2 ~= m2 then
    return true, nil
  end

  local got = MODE_NAME[r.mode]
  local wanted = {}
  for _, entry in ipairs(allow) do
    local c = canon_mode(entry)
    if c then
      wanted[#wanted + 1] = c
      if c == got then
        return true, nil
      end
    end
  end

  -- An allowlist naming nothing recognizable is a spec bug, not a user error;
  -- refusing every invocation over it would be the wrong failure mode.
  if #wanted == 0 then
    return true, nil
  end

  table.sort(wanted)
  return false,
    ("this route accepts a %s selection, got %s"):format(
      table.concat(wanted, " or "),
      got or "none"
    )
end

--- Assemble the handler context.
---@return Lib.UserCmd.Composer.Ctx
function M.build_ctx(args, pos, flag_values, kv_values, rest, path, opts)
  local mode, col1, col2
  if opts.range and opts.range > 0 then
    mode, col1, col2 = visual_info()
  end

  return {
    args = args,
    pos = pos,
    flags = flag_values or {},
    kv = kv_values or {},
    rest = rest,
    path = path,
    bang = opts.bang or false,
    range = {
      line1 = opts.line1 or 0,
      line2 = opts.line2 or 0,
      count = opts.count or -1,
      range = opts.range or 0,
      mode = mode,
      col1 = col1,
      col2 = col2,
    },
    raw = opts,
  }
end

return M
