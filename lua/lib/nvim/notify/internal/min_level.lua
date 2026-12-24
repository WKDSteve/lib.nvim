---@module 'lib.nvim.notify.internal.min_level'
---@brief The minimum level per source, `notify.setup({ min_level = ... })`.
---@description
--- A message below the level set for its source is not shown; errors are
--- always shown. The name of a message is the `source` of its notifier, else
--- the `[name]` prefix of the notifier or of the message itself. Names are
--- compared without case. A key covers its own name and what is below it at a
--- dot (`lib.nvim` covers `lib.nvim.deps`, not `lib.nvimx`); the longest key
--- wins, then `"*"`, else nothing is filtered.
---
--- Everything on the reporting path is plain Lua: a message may come from a
--- fast event.
---
--- Internal to `lib.nvim.notify` -- set it through `notify.setup`.

local M = {}

local ERROR = vim.log.levels.ERROR

local VALUES = {
  trace = vim.log.levels.TRACE,
  debug = vim.log.levels.DEBUG,
  info = vim.log.levels.INFO,
  warn = vim.log.levels.WARN,
  error = ERROR,
}

---@type table<string, integer> Lowercased key to lowest level shown
local levels = {}
---@type table<string, string> Lowercased key to the spelling it was set with
local keys = {}
---@type string[] Entries of the last `set` that were ignored, as `key = value`
local rejected = {}
--- Names of the notifiers and messages of this session, as they spell them, for `:checkhealth`.
---@type table<string, true>
local seen = {}

---The name in a prefix such as `[gitsuite]` or `tasks:`, nil when there is none.
---@param prefix any
---@return string|nil
local function from_prefix(prefix)
  if type(prefix) ~= "string" then
    return nil
  end
  local name = vim.trim(prefix):gsub(":$", "")
  name = vim.trim(name:match("^%[(.*)%]$") or name)
  return name ~= "" and name or nil
end

---The name a message is filtered by: `source`, else `prefix`, else a leading
---`[name]` in the message.
---@param source any
---@param prefix any
---@param message any
---@return string|nil
function M.name(source, prefix, message)
  if type(source) == "string" and source ~= "" then
    return source
  end
  local name = from_prefix(prefix)
  if name then
    return name
  end
  if type(message) == "string" then
    return from_prefix(message:match("^%s*(%[[^%]\n]*%])"))
  end
  return nil
end

---@param name string|nil
---@return nil
function M.note(name)
  if name then
    seen[name] = true
  end
end

---True when `folded` (a lowercased name) is `key` or below it at a dot.
---@param folded string
---@param key string
---@return boolean
local function falls_under(folded, key)
  return folded == key or folded:sub(1, #key + 1) == key .. "."
end

---The longest key that covers `name`, `"*"` not counted.
---@param name string
---@return string|nil key Lowercased
local function key_for(name)
  local folded = name:lower()
  if levels[folded] then
    return folded
  end
  local best
  -- over the keys, not over the dots of the name: a name may come out of a message text
  for key in pairs(levels) do
    if key ~= "*" and (not best or #key > #best) and falls_under(folded, key) then
      best = key
    end
  end
  return best
end

---`note` for a name met while reporting, which may come out of the message text
---("[17/500] copying"): kept only while a setting covers it, so `seen` does not
---grow with every such message.
---@param name string|nil
---@return nil
function M.note_covered(name)
  if name and key_for(name) then
    seen[name] = true
  end
end

---True once any level is set. Without one, no reporting path does any extra work.
---@return boolean
function M.active()
  return next(levels) ~= nil
end

---@param name string|nil
---@param level any vim.log.levels value
---@return boolean suppressed
function M.suppressed(name, level)
  if type(level) ~= "number" or level >= ERROR then
    return false
  end
  local key = name and key_for(name)
  local min = levels[key or "*"]
  return min ~= nil and level < min
end

---The level of a configured value, nil when it cannot be used.
---@param value any
---@return integer|nil
local function level_of(value)
  if type(value) == "string" then
    return VALUES[value:lower()]
  end
  if type(value) == "number" and value % 1 == 0 then
    if value >= vim.log.levels.TRACE and value <= ERROR then
      return value
    end
  end
  return nil
end

---Replaces the table of minimum levels. Entries it cannot use are ignored and
---named in one warning. Of two spellings of one name with different levels the
---lower level counts, so nothing is hidden that one of them would show.
---@param spec any `table<string, string|integer>`
---@return nil
function M.set(spec)
  local new, spelled, bad = {}, {}, {}
  if type(spec) ~= "table" then
    bad[1] = ("min_level = %s (expected a table)"):format(vim.inspect(spec))
  else
    -- sorted: which of two spellings is kept does not depend on the order of `pairs`
    local order = vim.tbl_keys(spec)
    table.sort(order, function(a, b)
      return tostring(a) < tostring(b)
    end)
    local function ignored(key)
      return ("%s = %s"):format(tostring(key), vim.inspect(spec[key]))
    end
    for _, key in ipairs(order) do
      local level = level_of(spec[key])
      if level and type(key) == "string" then
        local folded = key:lower()
        local other = spelled[folded]
        if not other then
          new[folded], spelled[folded] = level, key
        elseif level < new[folded] then
          bad[#bad + 1] = ignored(other) .. " (same name as " .. key .. ")"
          new[folded], spelled[folded] = level, key
        elseif level > new[folded] then
          bad[#bad + 1] = ignored(key) .. " (same name as " .. other .. ")"
        end
      else
        bad[#bad + 1] = ignored(key)
      end
    end
  end
  table.sort(bad)
  levels, keys, rejected = new, spelled, bad

  if #bad > 0 then
    local text = "[lib.nvim.notify] min_level: ignored "
      .. table.concat(bad, ", ")
      .. " (use debug, info, warn or error; errors are always shown)"
    local function warn()
      vim.notify(text, vim.log.levels.WARN)
    end
    if vim.in_fast_event() then
      vim.schedule(warn)
    else
      warn()
    end
  end
end

---@class Lib.Notify.MinLevel.Entry
---@field key string The key as it was set
---@field name string The key as the reporting plugin spells it; `key` when none was seen
---@field level integer
---@field known boolean Some name of this session falls under it

---@class Lib.Notify.MinLevel.Report
---@field levels Lib.Notify.MinLevel.Entry[] Sorted by key, without case
---@field rejected string[]

---How the notifiers of this session spell `folded`: its own name, else the
---start of the names below it. `key` when that is one of them.
---@param folded string
---@param key string
---@return string|nil
local function spelling(folded, key)
  local exact, below = {}, {}
  for name in pairs(seen) do
    local lower = name:lower()
    if lower == folded then
      exact[#exact + 1] = name
    elseif falls_under(lower, folded) then
      below[#below + 1] = name:sub(1, #folded)
    end
  end
  local found = #exact > 0 and exact or below
  if vim.tbl_contains(found, key) then
    return key
  end
  table.sort(found)
  return found[1]
end

---The settings, for `:checkhealth`.
---@return Lib.Notify.MinLevel.Report
function M.report()
  local order = vim.tbl_keys(levels)
  table.sort(order)
  local out = {}
  for _, folded in ipairs(order) do
    local key = keys[folded]
    local name = folded ~= "*" and spelling(folded, key) or nil
    out[#out + 1] = {
      key = key,
      name = name or key,
      level = levels[folded],
      known = folded == "*" or name ~= nil,
    }
  end
  return { levels = out, rejected = vim.list_slice(rejected) }
end

return M
