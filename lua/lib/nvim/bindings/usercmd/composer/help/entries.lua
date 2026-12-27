---@module 'lib.nvim.bindings.usercmd.composer.help.entries'
--- The option list for one command-line state: which subcommands, arguments,
--- flags and key=value pairs can follow what has been typed so far.
---
--- Pure -- no windows, no globals -- and read from the same route tree that
--- drives dispatch and `<Tab>` completion, so the list can never drift from
--- what the command accepts. The float (`help.ui`) and the cmdline wiring
--- (`help`) only draw and insert what this returns.

local tree = require("lib.nvim.bindings.usercmd.composer.tree")
local flags = require("lib.nvim.bindings.usercmd.composer.flags")
local kv = require("lib.nvim.bindings.usercmd.composer.kv")
local format = require("lib.nvim.bindings.usercmd.composer.format")
local complete = require("lib.nvim.bindings.usercmd.composer.complete")
local argtypes = require("lib.nvim.bindings.usercmd.composer.argtypes")
local greedy = require("lib.nvim.bindings.usercmd.composer.greedy")

local M = {}

---@class Lib.UserCmd.Composer.Help.Entry
---@field kind     "heading"|"sub"|"group"|"value"|"flag"|"kv"|"hint"
---@field label    string         # what the row shows
---@field insert?  string         # text put on the command line (absent: not pickable)
---@field desc?    string         # one short line
---@field partial? boolean        # insert continues (`--type=`, `key=`): no trailing space

---@class Lib.UserCmd.Composer.Help.Result
---@field items      Lib.UserCmd.Composer.Help.Entry[]
---@field filtered   boolean   # the typed lead narrowed the list
---@field node       Lib.UserCmd.Composer.Node
---@field consumed   integer   # literal tokens the tree walk matched

--- Longest group summary ("a, b, c ...") shown as a group's description.
local SUMMARY_MAX = 44

---@internal
--- "a, b, c ..." for a group that has no description of its own.
---@param node Lib.UserCmd.Composer.Node
---@return string
local function summarize(node)
  local keys, len = {}, 0
  for _, k in ipairs(tree.child_keys(node)) do
    if complete.child_visible(node.children[k]) then
      keys[#keys + 1] = k
      -- Enough to fill the line (keys are sorted, so the shown prefix is the
      -- same): the rest would only run more `check`/`available` predicates.
      len = len + #k + 2
      if len > SUMMARY_MAX + 4 then
        break
      end
    end
  end
  local text = table.concat(keys, ", ")
  if #text > SUMMARY_MAX then
    text = text:sub(1, SUMMARY_MAX - 4):gsub("[,%s]+%S*$", "") .. " ..."
  end
  return text
end

---@internal
--- Entries for a closed set of values (`enum` or completion-only `values`).
---@param values string[]
---@param descs table<string, string>|nil
---@param prefix string|nil  # text before the value (`--type=`), if any
---@return Lib.UserCmd.Composer.Help.Entry[]
local function value_entries(values, descs, prefix)
  local out = {}
  for _, v in ipairs(values) do
    out[#out + 1] = {
      kind = "value",
      label = v,
      insert = (prefix or "") .. v,
      desc = descs and descs[v] or nil,
    }
  end
  return out
end

---@internal
--- Whether `tok` already passed this flag (long, `--name=…`, or short).
---@param spec Lib.UserCmd.Composer.FlagSpec
---@param tok string
---@return boolean
local function flag_used(spec, tok)
  if tok == "--" .. spec.name or vim.startswith(tok, "--" .. spec.name .. "=") then
    return true
  end
  return spec.short ~= nil and tok == "-" .. spec.short
end

--- The one-line text of a flag: its own `desc`, or -- for a `no-<name>`
--- negation that carries none -- the negated flag's text behind "Off: ", so
--- the dozens of `--no-x` twins (replacer.nvim has 20) need no text of their
--- own. nil when there is nothing to show.
---@param route Lib.UserCmd.Composer.Route
---@param spec Lib.UserCmd.Composer.FlagSpec
---@return string|nil
function M.flag_desc(route, spec)
  if spec.desc and spec.desc ~= "" then
    return spec.desc
  end
  local positive = spec.name:match("^no%-(.+)$")
  if positive then
    for _, other in ipairs(route.flags or {}) do
      if other.name == positive and other.desc and other.desc ~= "" then
        return "Off: " .. other.desc
      end
    end
  end
  return nil
end

---@internal
--- The flag rows of a route (without those already given, unless repeatable).
---@param route Lib.UserCmd.Composer.Route
---@param tail string[]  # tokens after the matched literals
---@return Lib.UserCmd.Composer.Help.Entry[]
local function flag_entries(route, tail)
  local out = {}
  for _, spec in ipairs(route.flags or {}) do
    local used = false
    for _, tok in ipairs(tail) do
      if flag_used(spec, tok) then
        used = true
        break
      end
    end
    if not used or spec.repeatable then
      local label = "--" .. spec.name .. (spec.short and ("|-" .. spec.short) or "")
      -- A flag whose value is optional is complete on its own (`--changed`
      -- binds true): the bare form is what gets inserted, `=value` is typed on.
      local needs_value = not spec.bool and not spec.optional_value
      if not spec.bool then
        local closed = spec.enum or spec.values
        local value = closed and ("<" .. table.concat(closed, "|") .. ">") or "<value>"
        label = label .. (spec.optional_value and ("[=" .. value .. "]") or ("=" .. value))
      end
      out[#out + 1] = {
        kind = "flag",
        label = label,
        insert = "--" .. spec.name .. (needs_value and "=" or ""),
        partial = needs_value,
        desc = M.flag_desc(route, spec),
      }
    end
  end
  return out
end

---@internal
--- The key= rows of a route (without keys already given).
---@param route Lib.UserCmd.Composer.Route
---@param tail string[]
---@return Lib.UserCmd.Composer.Help.Entry[]
local function kv_entries(route, tail)
  local out = {}
  for _, spec in ipairs(route.kv or {}) do
    local used = false
    for _, tok in ipairs(tail) do
      if vim.startswith(tok, spec.key .. "=") then
        used = true
        break
      end
    end
    if not used then
      local hint = spec.enum and ("<" .. table.concat(spec.enum, "|") .. ">") or "<value>"
      out[#out + 1] = {
        kind = "kv",
        label = spec.key .. "=" .. hint,
        insert = spec.key .. "=",
        partial = true,
        desc = spec.desc,
      }
    end
  end
  return out
end

---@internal
--- The next positional argument of `route`, given how many are filled.
---@param route Lib.UserCmd.Composer.Route
---@param filled integer
---@return Lib.UserCmd.Composer.ArgSpec|nil
local function next_arg(route, filled)
  local specs = route.args or {}
  local spec = specs[filled + 1]
  if not spec then
    local last = specs[#specs]
    if last and (last.variadic or last.greedy) then
      return last
    end
  end
  return spec
end

--- The built-in argument types whose name already says what is expected.
---@type table<string, true>
local SELF_EXPLAINING = {
  INT = true,
  FLOAT = true,
  BOOL = true,
  PATH = true,
  DIR = true,
  FILE = true,
  BUFFER = true,
  WINDOW = true,
}

--- Most candidates a custom type's completion adds to the float; the rest is reachable with <Tab>.
local MAX_TYPE_VALUES = 40

---@internal
--- The values the float lists for an argument or flag value: its closed set (`enum`, completion-only
--- `values`), else what the completion of its CUSTOM type offers for an empty lead. The built-in types are
--- left out (`PATH`/`BUFFER` would list the file system or every buffer). The completion is the author's
--- own code: a throwing one is the same as offering nothing.
---@param spec table  # an ArgSpec, FlagSpec or KvSpec
---@return string[]|nil
local function closed_values(spec)
  local closed = spec.enum or spec.values
  if closed and #closed > 0 then
    return closed
  end
  if not spec.type or spec.type == "STRING" or SELF_EXPLAINING[spec.type] then
    return nil
  end
  local def = argtypes.get(spec.type)
  if not def or not def.complete then
    return nil
  end
  local ok, got = pcall(def.complete, "", spec, nil)
  if not ok or type(got) ~= "table" then
    return nil
  end
  local out, seen = {}, {}
  for _, v in ipairs(got) do
    if type(v) == "string" and v ~= "" and not seen[v] then
      seen[v] = true
      out[#out + 1] = v
      if #out >= MAX_TYPE_VALUES then
        break
      end
    end
  end
  return #out > 0 and out or nil
end

--- The one-line text of a positional argument: its own `desc`, else the text
--- of its (custom) type -- written once per type, not once per use -- else
--- the name of a built-in type. nil for a plain string with nothing to say.
---@param spec Lib.UserCmd.Composer.ArgSpec
---@return string|nil
function M.arg_desc(spec)
  if spec.desc and spec.desc ~= "" then
    return spec.desc
  end
  local def = spec.type and argtypes.get(spec.type)
  if def and def.desc and def.desc ~= "" then
    return def.desc
  end
  if spec.type and SELF_EXPLAINING[spec.type] then
    return spec.type
  end
  return nil
end

--- Whether an argument says enough about itself in the float: a text of its
--- own or of its type; an enum needs a `desc` or per-value texts; a built-in
--- typed value (`INT`, `PATH` ...) explains itself.
---@param spec Lib.UserCmd.Composer.ArgSpec
---@return boolean
function M.arg_documented(spec)
  if spec.enum or spec.values then
    return (spec.desc ~= nil and spec.desc ~= "")
      or (spec.enum_desc ~= nil and next(spec.enum_desc) ~= nil)
  end
  return M.arg_desc(spec) ~= nil
end

---@internal
--- Rows for the next positional argument: its closed values when it has any
--- (behind an inert "{name}  what it is for" row when it has a text), otherwise
--- that one inert row alone.
---@param spec Lib.UserCmd.Composer.ArgSpec
---@return Lib.UserCmd.Composer.Help.Entry[]
local function arg_entries(spec)
  local values = closed_values(spec)
  if values and #values > 0 then
    local out = value_entries(values, spec.enum_desc, nil)
    if spec.desc and spec.desc ~= "" then
      table.insert(out, 1, { kind = "hint", label = format.arg_token(spec), desc = spec.desc })
    end
    return out
  end
  return { { kind = "hint", label = format.arg_token(spec), desc = M.arg_desc(spec) } }
end

---@internal
--- The section an `--name=<lead>` / `key=<lead>` lead is typing a value for.
---@param route Lib.UserCmd.Composer.Route|nil
---@param lead string
---@param kv_only? boolean  # after a bare `--`: only `key=` values are still special
---@return Lib.UserCmd.Composer.Help.Entry[]|nil
local function value_of_lead(route, lead, kv_only)
  if not route then
    return nil
  end
  local fname = (not kv_only) and lead:match("^%-%-([%w_%-]+)=") or nil
  if fname then
    for _, spec in ipairs(route.flags or {}) do
      if spec.name == fname and not spec.bool then
        local closed = closed_values(spec)
        if closed and #closed > 0 then
          return value_entries(closed, spec.enum_desc, "--" .. fname .. "=")
        end
        return {
          {
            kind = "hint",
            label = "--" .. fname .. "=<value>",
            desc = spec.desc or spec.type,
          },
        }
      end
    end
    return nil
  end
  local key = lead:match("^([%w_%-]+)=")
  if key then
    for _, spec in ipairs(route.kv or {}) do
      if spec.key == key then
        local values = closed_values(spec)
        if values and #values > 0 then
          return value_entries(values, spec.enum_desc, key .. "=")
        end
        return { { kind = "hint", label = key .. "=<value>", desc = spec.desc or spec.type } }
      end
    end
  end
  return nil
end

---@internal
--- `--name <lead>`: the flag's value is the next token (flags.split accepts
--- that spelling), so the line is waiting for one of its enum values.
---@param route Lib.UserCmd.Composer.Route|nil
---@param committed string[]
---@return Lib.UserCmd.Composer.Help.Entry[]|nil
local function pending_flag_value(route, committed)
  local last = committed[#committed]
  if not (route and last) then
    return nil
  end
  -- `--name` or its short alias `-x`: both take the next token as the value.
  local spec = flags.find_short_spec(route, last)
  local shown = "-" .. (spec and spec.short or "")
  if not spec then
    local name = last:match("^%-%-([%w_%-]+)$")
    for _, candidate in ipairs(name and route.flags or {}) do
      if candidate.name == name then
        spec = candidate
        shown = "--" .. name
        break
      end
    end
  end
  if not spec or spec.bool or spec.optional_value then
    return nil
  end
  local closed = closed_values(spec)
  if closed and #closed > 0 then
    return value_entries(closed, spec.enum_desc, nil)
  end
  return { { kind = "hint", label = shown .. " <value>", desc = spec.desc or spec.type } }
end

---@internal
--- Keep the pickable entries whose `insert` starts with `lead`.
---@param entries Lib.UserCmd.Composer.Help.Entry[]
---@param lead string
---@return Lib.UserCmd.Composer.Help.Entry[]
local function narrow(entries, lead)
  if lead == "" then
    return entries
  end
  local out = {}
  for _, e in ipairs(entries) do
    if e.insert and vim.startswith(e.insert, lead) then
      out[#out + 1] = e
    end
  end
  return out
end

--- The family a child of the help's node belongs to: its own route's, else
--- (a group without a route of its own) that of its first route below it.
---@param node Lib.UserCmd.Composer.Node
---@return string|nil
local function family_of(node)
  if node.route and type(node.route.family) == "string" and node.route.family ~= "" then
    return node.route.family
  end
  for _, k in ipairs(tree.child_keys(node)) do
    local f = family_of(node.children[k])
    if f then
      return f
    end
  end
  return nil
end

--- `subs` as help sections: one per family, ordered by `order` (the spec's
--- `families`) and then by first appearance, the entries without a family last
--- under "Subcommands". No family anywhere: the single "Subcommands" section,
--- exactly as before families existed.
---@param subs { entry: Lib.UserCmd.Composer.Help.Entry, family: string|nil }[]
---@param order string[]|nil
---@return { title: string, entries: Lib.UserCmd.Composer.Help.Entry[] }[]
local function family_sections(subs, order)
  local by, seen, titles, rest = {}, {}, {}, {}
  for _, f in ipairs(order or {}) do
    if not seen[f] then
      seen[f] = true
      titles[#titles + 1] = f
    end
  end
  for _, s in ipairs(subs) do
    if s.family then
      if not seen[s.family] then
        seen[s.family] = true
        titles[#titles + 1] = s.family
      end
      by[s.family] = by[s.family] or {}
      table.insert(by[s.family], s.entry)
    else
      rest[#rest + 1] = s.entry
    end
  end
  local out = {}
  for _, t in ipairs(titles) do
    if by[t] then
      out[#out + 1] = { title = t, entries = by[t] }
    end
  end
  -- One family and nothing else (typically the level below a group, whose
  -- routes all carry the group's family): a heading that groups nothing. The
  -- level is listed as it was before families, under "Subcommands".
  if #out == 1 and #rest == 0 then
    return { { title = "Subcommands", entries = out[1].entries } }
  end
  out[#out + 1] = { title = "Subcommands", entries = rest }
  return out
end

--- Compute the option list for the tokens typed so far.
---
--- `committed` are the finished tokens after the command word; `lead` is the
--- token being typed (`""` when the line ends in a space). A lead narrows the
--- list by prefix -- and when nothing matches it, the whole list is returned
--- instead of an empty float (`filtered = false`).
---@param root Lib.UserCmd.Composer.Node
---@param committed string[]
---@param lead? string
---@return Lib.UserCmd.Composer.Help.Result
function M.compute(root, committed, lead)
  lead = lead or ""
  local node, consumed = tree.walk(root, committed)
  local route = node.route

  local tail = {}
  for i = consumed + 1, #committed do
    tail[#tail + 1] = committed[i]
  end
  local clean = route and flags.strip(route, tail) or tail
  clean = route and kv.strip(route, clean) or clean
  local filled = #clean

  ---@type { title: string, entries: Lib.UserCmd.Composer.Help.Entry[] }[]
  local sections = {}
  local function add(title, entries)
    if entries and #entries > 0 then
      sections[#sections + 1] = { title = title, entries = entries }
    end
  end

  -- Everything after a bare `--` is positional for FLAGS (flags.split stops
  -- there), so no flag rows or flag values are offered past it. key=value
  -- pairs are another matter: kv.split knows nothing of `--`, so they stay.
  local after_dashes = false
  for _, tok in ipairs(tail) do
    if tok == "--" then
      after_dashes = true
      break
    end
  end

  local value_section
  if not after_dashes then
    value_section = value_of_lead(route, lead) or pending_flag_value(route, committed)
  else
    value_section = value_of_lead(route, lead, true)
  end
  if value_section then
    add("Value", value_section)
  else
    if next(node.children) ~= nil and (filled == 0 or not route) then
      local subs = {}
      for _, k in ipairs(tree.child_keys(node)) do
        local child = node.children[k]
        if complete.child_visible(child) then
          local group = next(child.children) ~= nil
          local desc = child.route and child.route.desc or nil
          if not desc and group then
            desc = summarize(child)
          end
          subs[#subs + 1] = {
            entry = {
              kind = group and "group" or "sub",
              label = k,
              insert = k,
              desc = desc,
            },
            family = family_of(child),
          }
        end
      end
      for _, sec in ipairs(family_sections(subs, root.families)) do
        add(sec.title, sec.entries)
      end
    end
    if route then
      local spec = next_arg(route, filled)
      if spec then
        local rows = arg_entries(spec)
        if spec.greedy then
          -- A value already begun is not a slot to pick another one for; a picked value with blanks is
          -- escaped, so that it stays one token on the line.
          if filled >= #route.args then
            rows = { { kind = "hint", label = format.arg_token(spec), desc = M.arg_desc(spec) } }
          end
          for _, row in ipairs(rows) do
            row.insert = row.insert and greedy.escape(row.insert)
          end
        end
        add("Argument", rows)
      end
      if not after_dashes then
        add("Flags", flag_entries(route, tail))
      end
      add("Key=value", kv_entries(route, tail))
    end
  end

  local filtered = false
  local items = {}
  local function flatten(narrowed)
    items = {}
    for _, sec in ipairs(sections) do
      local entries = narrowed and narrow(sec.entries, lead) or sec.entries
      if #entries > 0 then
        items[#items + 1] = { kind = "heading", label = sec.title }
        for _, e in ipairs(entries) do
          items[#items + 1] = e
        end
      end
    end
  end

  flatten(true)
  if #items == 0 and lead ~= "" then
    flatten(false)
  else
    filtered = lead ~= ""
  end

  return { items = items, filtered = filtered, node = node, consumed = consumed }
end

return M
