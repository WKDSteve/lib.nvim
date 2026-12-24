---@module 'lib.nvim.notify.internal.min_level'
---@brief The minimum level per source, `notify.setup({ min_level = ... })`.
---@description
--- A message below the level set for its source is not shown; errors are
--- always shown. The name of a message is the `source` of its notifier, else
--- the `[name]` prefix of the notifier or of the message itself. Resolution:
--- the whole name, then its first dot-separated segment, then `"*"`, else
--- nothing is filtered.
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

---@type table<string, integer>
local levels = {}
---@type string[] Entries of the last `set` that were ignored, as `key = value`
local rejected = {}
--- Names of the notifiers and messages of this session, for `:checkhealth`.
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

---`note` for a name met while reporting, which may come out of the message text
---("[17/500] copying"): kept only while a setting covers it, so `seen` does not
---grow with every such message.
---@param name string|nil
---@return nil
function M.note_covered(name)
  if name and (levels[name] or levels[name:match("^[^.]*")]) then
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
  local min
  if name then
    min = levels[name] or levels[name:match("^[^.]*")]
  end
  min = min or levels["*"]
  return min ~= nil and level < min
end

---Replaces the table of minimum levels. Entries it cannot use are ignored and
---named in one warning.
---@param spec any `table<string, string|integer>`
---@return nil
function M.set(spec)
  local new, bad = {}, {}
  if type(spec) ~= "table" then
    bad[1] = ("min_level = %s (expected a table)"):format(vim.inspect(spec))
  else
    for key, value in pairs(spec) do
      local level
      if type(value) == "string" then
        level = VALUES[value:lower()]
      elseif type(value) == "number" and value % 1 == 0 then
        if value >= vim.log.levels.TRACE and value <= ERROR then
          level = value
        end
      end
      if level and type(key) == "string" then
        new[key] = level
      else
        bad[#bad + 1] = ("%s = %s"):format(tostring(key), vim.inspect(value))
      end
    end
  end
  table.sort(bad)
  levels, rejected = new, bad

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

---@class Lib.Notify.MinLevel.Report
---@field levels { key: string, level: integer, known: boolean }[] Sorted by key; `known`: some name of this session falls under it
---@field rejected string[]

---The settings, for `:checkhealth`.
---@return Lib.Notify.MinLevel.Report
function M.report()
  local out = {}
  for key, level in pairs(levels) do
    local known = key == "*"
    for name in pairs(seen) do
      if known then
        break
      end
      known = name == key or name:match("^[^.]*") == key
    end
    out[#out + 1] = { key = key, level = level, known = known }
  end
  table.sort(out, function(a, b)
    return a.key < b.key
  end)
  return { levels = out, rejected = vim.list_slice(rejected) }
end

return M
