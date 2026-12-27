---@module 'lib.nvim.bindings.usercmd.composer.complete'
--- Completion engine. Derived entirely from the route tree: at the current slot
--- it offers subcommand literals, or — once literals are exhausted — the current
--- positional arg's completer. Adding a route or arg type extends `<Tab>` for
--- free.
---
--- A literal whose own route declares `check` or `available` and currently
--- fails it is dropped from the offered subcommands. The two are deliberately
--- NOT the same field: `check` is also surfaced by checkhealth/check_all as an
--- error (a route that is genuinely broken without its dependency), while
--- `available` affects completion only and is never read by checkhealth (a
--- route that is merely one of several interchangeable optional backends,
--- where one being absent was already designed to be informational, not an
--- error -- see each field's own doc in `@types`). Gating completion on BOTH
--- lets a hard `check` failure stay out of `<Tab>` too, without forcing a
--- soft `available` failure to start looking like a health-check error.

local tree = require("lib.nvim.bindings.usercmd.composer.tree")
local tokens = require("lib.nvim.bindings.usercmd.composer.tokens")
local argtypes = require("lib.nvim.bindings.usercmd.composer.argtypes")
local flags = require("lib.nvim.bindings.usercmd.composer.flags")
local kv = require("lib.nvim.bindings.usercmd.composer.kv")
local greedy = require("lib.nvim.bindings.usercmd.composer.greedy")

local M = {}

---@internal
--- `pcall`-guarded like `check.lua`'s own use of `route.check`: a throwing
--- predicate must not take down completion for every other candidate, and a
--- broken one fails OPEN (stays visible) rather than silently hiding a
--- command a typo in its own predicate happened to break.
---@param predicate fun(): boolean, string|nil
---@return boolean visible
local function passes(predicate)
  local pok, cok = pcall(predicate)
  if not pok then
    return true
  end
  return cok ~= false
end

---@internal
--- Whether a child node's own literal token should be offered as a
--- completion candidate: true unless that child is itself a terminal route
--- whose `check` or `available` currently fails (see `@types` for why both
--- are consulted here but only `check` is surfaced by checkhealth).
---
--- Only a child's OWN route is consulted -- an intermediate node (no route
--- of its own, e.g. `ui` under `ui diffview open`) has nothing to check and
--- always stays visible; its children are filtered independently the next
--- time `<Tab>` walks into them.
---@param node Lib.UserCmd.Composer.Node
---@return boolean
function M.child_visible(node)
  local route = node.route
  if not route then
    return true
  end
  if route.check and not passes(route.check) then
    return false
  end
  if route.available and not passes(route.available) then
    return false
  end
  return true
end

--- The command modifiers that can stand before a user command, each with the shortest
--- abbreviation Vim accepts. All lowercase, so none can be a user command.
---@type { [1]: string, [2]: integer }[]
local MODIFIERS = {
  { "aboveleft", 3 },
  { "belowright", 3 },
  { "botright", 2 },
  { "browse", 3 },
  { "confirm", 4 },
  { "hide", 3 },
  { "horizontal", 3 },
  { "keepalt", 5 },
  { "keepjumps", 5 },
  { "keepmarks", 3 },
  { "keeppatterns", 5 },
  { "leftabove", 5 },
  { "lockmarks", 3 },
  { "noautocmd", 3 },
  { "noswapfile", 3 },
  { "rightbelow", 6 },
  { "sandbox", 3 },
  { "silent", 3 },
  { "tab", 3 },
  { "topleft", 2 },
  { "unsilent", 3 },
  { "verbose", 4 },
  { "vertical", 4 },
}

---@internal
---@param word string
---@return boolean
local function is_modifier(word)
  for _, m in ipairs(MODIFIERS) do
    if #word >= m[2] and m[1]:sub(1, #word) == word then
      return true
    end
  end
  return false
end

---@internal
--- `cmd_line` without its leading command modifiers (`silent!`, `tab`, `3verbose`, …).
---@param cmd_line string
---@return string
local function drop_modifiers(cmd_line)
  while true do
    local word, rest = cmd_line:match("^%s*%d*(%l+)!?%s+(.*)$")
    if not word or not is_modifier(word) then
      return cmd_line
    end
    cmd_line = rest
  end
end

--- Shared with `composer.help`, which reads the same command lines.
---@internal
M._drop_modifiers = drop_modifiers

---@internal
--- The committed tokens of a command line, and whether the line ends inside a
--- quote that is still open (only ever true with `quotes`).
---@param cmd_line string
---@param arg_lead string
---@param quotes? boolean
---@return string[] committed
---@return boolean inside_quote
local function split_committed(cmd_line, arg_lead, quotes)
  -- Drop everything up to and including the first whitespace run: that first
  -- token is the command word (with any range/bang prefix, which contain no
  -- spaces), leaving only the argument portion.
  local rest = drop_modifiers(cmd_line):gsub("^%s*%S+%s*", "", 1)
  local toks = {}
  if quotes then
    -- The verb reads quotes itself (`spec.quotes`), so `"foo bar"` is ONE
    -- token here too. The token touching the end of the line is the one being
    -- typed, whatever Neovim calls its lead (inside a quote that is only its
    -- last word).
    local parts, open, unclosed = tokens.split_quoted(rest)
    for i = 1, #parts - (open and 1 or 0) do
      toks[i] = parts[i].value
    end
    return toks, unclosed
  end
  -- An escaped blank (from an earlier completion) joins two words into one token, as for dispatch.
  if rest:find("\\[ \t\\]") and rest:sub(-#arg_lead) == arg_lead then
    for i, part in ipairs(tokens.split_fargs(rest:sub(1, #rest - #arg_lead))) do
      toks[i] = part.value
    end
    return toks, false
  end
  for tok in rest:gmatch("%S+") do
    toks[#toks + 1] = tok
  end
  -- When the user is mid-token (arg_lead ~= ""), the last split token IS that
  -- in-progress lead — it is not committed yet, so drop it.
  if arg_lead ~= "" and #toks > 0 and toks[#toks] == arg_lead then
    toks[#toks] = nil
  end
  return toks, false
end

--- Split a command line into the committed tokens the user has already entered
--- (excluding the command word itself and the in-progress `arg_lead`).
---
--- `quotes` (a verb's `spec.quotes`) reads `'...'` / `"..."` as one token, the
--- way the verb's own tokenizer does; without it the line is split on blanks.
---@param cmd_line string
---@param arg_lead string
---@param quotes? boolean
---@return string[]
function M.committed(cmd_line, arg_lead, quotes)
  return (split_committed(cmd_line, arg_lead, quotes))
end

--- Compute completion candidates.
---@param root Lib.UserCmd.Composer.Node
---@param arg_lead string
---@param cmd_line string
---@param quotes? boolean  # the verb's `spec.quotes`
---@param cursor_pos? integer  # as Neovim hands it to the completion (default: end of the line)
---@return string[]
function M.candidates(root, arg_lead, cmd_line, quotes, cursor_pos)
  local committed, inside_quote = split_committed(cmd_line, arg_lead, quotes)
  -- Inside an unterminated quote the words are text, not options: a `--flag`
  -- or a literal there would be offered for a slot that is not being typed.
  if inside_quote then
    return {}
  end
  local node, consumed = tree.walk(root, committed)
  local route = node.route

  -- Currently typing a --flag, a bare "--", or a bare "-" (short-flag prefix)
  -- — only meaningful once a route is matched; a route with no declared flags
  -- falls through unchanged, see flags.lua.
  --
  -- A bare "--" is included even though a *committed* "--" is the
  -- end-of-options separator (flags.split stops flag parsing there). That
  -- separator costs nothing here: it is complete as typed, so reaching it
  -- needs a space, not a <Tab>. Excluding "--" instead cost the one keystroke
  -- at which "which flags does this route have?" is the obvious question,
  -- and answered it with silence -- worst on exactly the flag-rich commands
  -- where discovery matters most.
  if arg_lead:sub(1, 2) == "--" or arg_lead == "-" then
    return flags.candidates(route, arg_lead, quotes)
  end

  -- `--in <Tab>`: the word being typed is the value of that flag. A file name is offered the way it can
  -- stand there.
  local pending = route and flags.pending_value(route, { unpack(committed, consumed + 1) })
  if pending and argtypes.is_path(pending) then
    return argtypes.complete_token(arg_lead, pending, cmd_line, quotes)
  end

  -- Already typing "key=..." for a declared kv key — kv tokens have no
  -- marker prefix, so this is the only unambiguous signal; delegate fully.
  if route and route.kv and kv.parse_kv_token(arg_lead) then
    local out = kv.candidates(route, arg_lead, quotes)
    if #out > 0 then
      return out
    end
    -- unrecognized key=... : fall through, it's just a positional value
  end

  -- A `greedy` argument takes the rest of the line: its candidates are whole values with blanks, and
  -- are inserted so that dispatch reads them back.
  local typed = cmd_line:sub(1, cursor_pos or #cmd_line)
  local rest_of_line = drop_modifiers(typed):gsub("^%s*%S+%s*", "", 1)
  local greedy_out =
    greedy.complete(root, arg_lead, rest_of_line, cmd_line, quotes, M.child_visible)
  if greedy_out then
    return greedy_out
  end

  -- Tokens sitting past the last matched literal are already-filled
  -- positional args of node.route — flag-/kv-shaped tokens among them don't
  -- occupy a positional slot, so strip them before counting.
  local tail = {}
  for i = consumed + 1, #committed do
    tail[#tail + 1] = committed[i]
  end
  local clean = route and flags.strip(route, tail) or tail
  clean = route and kv.strip(route, clean) or clean
  local filled = #clean

  local out = {}

  -- Choosing a subcommand: at a node that has children and no positional args
  -- have been started yet.
  --
  -- A node can have BOTH literal children and a route of its own (the
  -- `path = {}` root-route shape, e.g. `:Open [target] [scope]` alongside
  -- `:Open viewer …`). Offering only the literals there hides every value the
  -- root route accepts — `:Open <Tab>` would list just "viewer" and none of
  -- the handler names. So the literals come first, then the route's own first
  -- positional; `tree.walk` still resolves an actually-typed literal to the
  -- child route, so the two never conflict at execution time.
  if next(node.children) ~= nil and filled == 0 then
    local visible_keys = {}
    for _, k in ipairs(tree.child_keys(node)) do
      if M.child_visible(node.children[k]) then
        visible_keys[#visible_keys + 1] = k
      end
    end
    out = argtypes.prefix(visible_keys, arg_lead)
    if route and route.args and route.args[1] then
      local seen = {}
      for _, c in ipairs(out) do
        seen[c] = true
      end
      for _, c in ipairs(argtypes.complete_token(arg_lead, route.args[1], cmd_line, quotes)) do
        if not seen[c] then
          out[#out + 1] = c
        end
      end
    end
  elseif route and route.args then
    -- Otherwise we are completing a positional argument of the matched route.
    local spec = route.args[filled + 1]
    if not spec then
      -- Past the declared slots: a variadic last arg keeps completing.
      local last = route.args[#route.args]
      if last and last.variadic then
        spec = last
      end
    end
    if spec then
      out = argtypes.complete_token(arg_lead, spec, cmd_line, quotes)
    end
  end

  -- kv tokens have no marker prefix, so "key=" prefixes are always a valid
  -- alternative alongside whatever else applies at this slot.
  if route and route.kv then
    for _, c in ipairs(kv.candidates(route, arg_lead)) do
      out[#out + 1] = c
    end
  end

  return out
end

--- Build the `complete` callback nvim expects: (arg_lead, cmd_line, cursor_pos).
---@param root_provider fun(): Lib.UserCmd.Composer.Node
---@param quotes? boolean|fun(): boolean  # the verb's `spec.quotes`; a function is asked on every call (the spec may change after registration)
---@return fun(arg_lead: string, cmd_line: string, cursor_pos: integer): string[]
function M.make(root_provider, quotes)
  return function(arg_lead, cmd_line, cursor_pos)
    local ok, out = pcall(function()
      local quoted = quotes
      if type(quoted) == "function" then
        quoted = quoted()
      end
      return M.candidates(root_provider(), arg_lead, cmd_line, quoted == true, cursor_pos)
    end)
    if not ok then
      return {}
    end
    return out
  end
end

return M
