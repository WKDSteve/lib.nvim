---@module 'lib.nvim.bindings.usercmd.composer.greedy'
--- A `greedy` last argument takes the rest of the line as typed. This is the half that dispatch,
--- completion and the help float share: where the blanks were, how a value is written on the command
--- line so that it is read back, and what `<Tab>` offers inside such a value.
---
--- Pure -- no registry, no editor state.

local tree = require("lib.nvim.bindings.usercmd.composer.tree")
local flags = require("lib.nvim.bindings.usercmd.composer.flags")
local kv = require("lib.nvim.bindings.usercmd.composer.kv")
local argtypes = require("lib.nvim.bindings.usercmd.composer.argtypes")
local tokens = require("lib.nvim.bindings.usercmd.composer.tokens")

local M = {}

---@param route Lib.UserCmd.Composer.Route|nil
---@return Lib.UserCmd.Composer.ArgSpec|nil spec  # the greedy last argument
---@return integer index
function M.spec_of(route)
  local specs = route and route.args or {}
  local last = specs[#specs]
  if last and last.greedy then
    return last, #specs
  end
  return nil, 0
end

--- The blanks before each of `fargs` in `line` (`opts.args`); nil when the line is not what `fargs` were
--- cut from (`vim.cmd{ args = ... }` hands over arguments that may hold blanks themselves).
---@param line string|nil
---@param fargs string[]
---@return string[]|nil
function M.gaps(line, fargs)
  if type(line) ~= "string" then
    return nil
  end
  local parts = tokens.split_fargs(line)
  if #parts ~= #fargs then
    return nil
  end
  local gaps = {}
  for i, part in ipairs(parts) do
    if part.value ~= fargs[i] then
      return nil
    end
    gaps[i] = part.gap
  end
  return gaps
end

--- `value` written as ONE token of the command line: every blank behind a backslash, and a backslash
--- doubled where it would be read as an escape. With `quotes` (`spec.quotes`) a leading quote and the
--- backslash before a quote are escaped too.
---@param value string
---@param quotes? boolean
---@return string
function M.escape(value, quotes)
  local special = quotes and [=[[\"'%s]]=] or "[\\ \t]"
  local out = {}
  for i = 1, #value do
    local ch, nxt = value:sub(i, i), value:sub(i + 1, i + 1)
    if ch == "\\" then
      out[#out + 1] = (nxt == "" or nxt:match(special)) and "\\\\" or "\\"
    elseif ch == " " or ch == "\t" or (quotes and i == 1 and (ch == '"' or ch == "'")) then
      out[#out + 1] = "\\" .. ch
    else
      out[#out + 1] = ch
    end
  end
  return table.concat(out)
end

---@internal
--- The flag whose value the next token would be (`--name ` / `-x `), if any.
---@param route Lib.UserCmd.Composer.Route
---@param tail string[]
---@return boolean
local function awaits_value(route, tail)
  local last = tail[#tail]
  if not last or vim.tbl_contains(tail, "--") then
    return false
  end
  local spec = flags.find_short_spec(route, last)
  if not spec and flags.is_flag_token(last) then
    spec = flags.find_spec(route, last:sub(3))
  end
  return spec ~= nil and not spec.bool and not spec.optional_value
end

---@internal
--- What to put in place of the lead so that the value continues with `rest`; nil when the line cannot
--- say it (a word there would be read as a flag or as a key=value pair).
---@param route Lib.UserCmd.Composer.Route
---@param rest string
---@param at_start boolean  # nothing of the value is typed before the lead
---@param stopped boolean   # a `--` is already there
---@param quotes boolean|nil
---@return string|nil
local function insertion(route, rest, at_start, stopped, quotes)
  if rest == "" or rest:find("[\r\n]") then
    return nil
  end
  local key = kv.parse_kv_token(rest)
  if key and kv.find_spec(route, key) then
    return nil
  end
  local declared = route.flags and #route.flags > 0
  if
    declared
    and not stopped
    and (flags.is_flag_token(rest) or rest == "--" or flags.find_short_spec(route, rest))
  then
    return at_start and ("-- " .. M.escape(rest, quotes)) or nil
  end
  return M.escape(rest, quotes)
end

--- `<Tab>` candidates when the slot being typed belongs to a greedy argument; nil when it does not.
---
--- The completer of the argument is asked with the whole value typed so far (`my se`), and each of its
--- candidates is offered as what has to replace `arg_lead` for the line to read as that value.
---@param root Lib.UserCmd.Composer.Node
---@param arg_lead string
---@param line string      # the arguments up to the cursor (command word removed)
---@param cmd_line string  # the full line, for the completer
---@param quotes boolean|nil
---@param visible fun(node: Lib.UserCmd.Composer.Node): boolean  # which subcommand literals to offer
---@return string[]|nil
function M.complete(root, arg_lead, line, cmd_line, quotes, visible)
  if arg_lead ~= "" and line:sub(-#arg_lead) ~= arg_lead then
    return nil
  end
  local head = line:sub(1, #line - #arg_lead)
  local parts = quotes and (tokens.split_quoted(head)) or tokens.split_fargs(head)
  local words = {}
  for i, part in ipairs(parts) do
    words[i] = part.value
  end

  local node, consumed = tree.walk(root, words)
  local route = node.route
  local spec, index = M.spec_of(route)
  if not route or not spec then
    return nil
  end

  local tail = { unpack(words, consumed + 1) }
  if awaits_value(route, tail) then
    return {}
  end
  local unflagged, flag_index = flags.strip(route, tail)
  local clean, kv_index = kv.strip(route, unflagged)
  if #clean < index - 1 then
    return nil -- an argument before the greedy one
  end

  -- what is already typed of the value, with the blanks before the lead
  local typed = {}
  for i = index, #clean do
    local at = kv_index and kv_index[i] or i
    at = consumed + (flag_index and flag_index[at] or at)
    if i > index then
      typed[#typed + 1] = parts[at].gap
    end
    typed[#typed + 1] = clean[i]
  end
  if #typed > 0 then
    typed[#typed + 1] = head:match("%s*$")
  end
  local begun = table.concat(typed)

  local lead_parts = quotes and (tokens.split_quoted(arg_lead)) or tokens.split_fargs(arg_lead)
  local lead = begun .. (lead_parts[1] and lead_parts[1].value or "")

  local out, seen = {}, {}
  local function add(candidate)
    if candidate and not seen[candidate] then
      seen[candidate] = true
      out[#out + 1] = candidate
    end
  end

  if begun == "" and #clean == 0 then
    local keys = {}
    for _, key in ipairs(tree.child_keys(node)) do
      if visible(node.children[key]) then
        keys[#keys + 1] = key
      end
    end
    for _, key in ipairs(argtypes.prefix(keys, arg_lead)) do
      add(key)
    end
  end

  local stopped = vim.tbl_contains(tail, "--")
  for _, value in ipairs(argtypes.complete(lead, spec, cmd_line)) do
    if vim.startswith(value, begun) then
      add(insertion(route, value:sub(#begun + 1), begun == "", stopped, quotes))
    end
  end

  for _, candidate in ipairs(kv.candidates(route, arg_lead)) do
    add(candidate)
  end
  return out
end

return M
