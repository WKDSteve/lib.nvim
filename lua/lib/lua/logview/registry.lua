---@module 'lib.lua.logview.registry'
--- The format register of the reading copy: the general formats lib.nvim ships
--- (`BUILTIN`), the formats plugins add with `register` (a product's own logs),
--- and the specs a user's config gives, resolved into the list `detect` scores.
---
--- `register(format, { before = id })` puts a plugin's format in front of the
--- format with that id (the order breaks ties: most specific first); without
--- `before` it goes to the end. A second `register` of the same id replaces the
--- first, `unregister(id)` takes it out again.
---
--- A spec of the config either adds a format (a new `id`) or changes a
--- registered one (its `id`): the fields it gives replace the format's,
--- `enabled = false` takes a format out. A new format needs an `id` and a way to
--- see where an entry starts (`is_start`, or `start` as a Lua pattern);
--- detection and parsing have defaults built from `start`, `time` and `level`
--- (the latter two only fill the default parse, they do not change a format's
--- own `parse`):
---
---   { id = "myapp", label = "MyApp", start = "^%d%d%d%d%-%d%d%-%d%d ",
---     time = "^(%S+ %S+)", level = "%[(%u+)%]" }
---
--- A spec that is not usable is reported (`issues`) and left out; the other
--- formats keep working. Formats of the config come first, so on equal
--- confidence the user's format wins.
---
--- Pure: no `vim`, no `os`; the caller reads its config and reports the issues.

local detect_mod = require("lib.lua.logview.detect")
local time = require("lib.lua.time.parse")

local M = {}

--- The general formats lib.nvim ships, most specific first (module names).
M.BUILTIN = {
  "lib.lua.logview.formats.browserstack",
  "lib.lua.logview.formats.appium",
  "lib.lua.logview.formats.serilog_text",
  "lib.lua.logview.formats.serilog_json",
  "lib.lua.logview.formats.flexnet",
  "lib.lua.logview.formats.hclog",
  "lib.lua.logview.formats.log4net",
  -- last: any line with a timestamp, so every format above it wins
  "lib.lua.logview.formats.docker",
}

--- Confidence of a config format detected by its `start` pattern.
M.START_CONFIDENCE = 0.8

--- Level words of the common log formats -> the reading copy's levels.
---@type table<string, Lib.Logview.Level>
M.LEVELS = {
  trace = "trace",
  trc = "trace",
  vrb = "trace",
  verbose = "trace",
  silly = "trace",
  debug = "debug",
  dbg = "debug",
  info = "info",
  inf = "info",
  information = "info",
  warn = "warn",
  wrn = "warn",
  warning = "warn",
  error = "error",
  err = "error",
  fatal = "fatal",
  ftl = "fatal",
  critical = "fatal",
  crit = "fatal",
}

--- A level word (`ERROR`, `[WRN]`, `Warning`) -> the reading copy's level, or nil.
---@param word string|nil
---@return Lib.Logview.Level|nil
function M.level_of(word)
  if type(word) ~= "string" then
    return nil
  end
  return M.LEVELS[(word:gsub("[%[%]%s]", "")):lower()]
end

--- The fallback: every line is an entry, nothing is parsed.
---@type Lib.Logview.Format
M.raw = {
  id = "raw",
  label = "unknown format",
  detect = function()
    return 0
  end,
  is_start = function()
    return true
  end,
  parse = function(raw)
    return { src = raw.src, src_end = raw.src_end, kind = "", text = raw.head }
  end,
}

--- Formats added by plugins, in the order they were registered.
---@type { format: Lib.Logview.Format, before?: string }[]
local registered = {}

--- Bumped on every `register`/`unregister`: `list` resolves again after a change.
local generation = 0

--- Whether `format` is usable as a format of the register; else why not.
---@param format any
---@return string|nil issue
local function check(format)
  if type(format) ~= "table" then
    return "not a table"
  end
  if type(format.id) ~= "string" or format.id == "" or format.id == "raw" then
    return 'needs an `id` (a string other than "raw")'
  end
  -- A report (`kind = "report"`) is cut by its `sections`, not by `parse`.
  local report = format.kind == "report" and type(format.sections) == "function"
  for _, field in ipairs({ "detect", "is_start", "parse" }) do
    if type(format[field]) ~= "function" and not (field == "parse" and report) then
      return ("%s: not a function"):format(field)
    end
  end
  for _, field in ipairs({ "parse", "finish", "header", "sections", "stream" }) do
    if format[field] ~= nil and type(format[field]) ~= "function" then
      return ("%s: not a function"):format(field)
    end
  end
  return nil
end

--- Add a format to the register (a plugin's own logs). The format is the module
--- table itself (or its module name, required here): `id`, `label`, `detect`,
--- `is_start`, `parse` and the optional `finish`, `header`, `kind`, `sections`
--- (a report, `kind = "report"` with `sections`, needs no `parse`).
--- A format already registered under the same id is replaced.
---@param format Lib.Logview.Format|string  the format, or the name of its module
---@param opts? { before?: string }  the id of the format it goes in front of (default: the end)
---@return Lib.Logview.Format format
function M.register(format, opts)
  if type(format) == "string" then
    format = require(format)
  end
  local issue = check(format)
  if issue then
    error("lib.lua.logview.registry.register: " .. issue, 2)
  end
  local before = opts and opts.before
  if before ~= nil and type(before) ~= "string" then
    error("lib.lua.logview.registry.register: `before` is not a format id", 2)
  end
  M.unregister(format.id)
  registered[#registered + 1] = { format = format, before = before }
  generation = generation + 1
  return format
end

--- Take a registered format out again (a format of `BUILTIN` stays: a spec with
--- `enabled = false` hides it).
---@param id string
---@return boolean removed
function M.unregister(id)
  for i, r in ipairs(registered) do
    if r.format.id == id then
      table.remove(registered, i)
      generation = generation + 1
      return true
    end
  end
  return false
end

--- The formats of the register before any config: `BUILTIN`, each registered
--- format in front of its `before` (at the end when that id is not there).
---@return Lib.Logview.Format[]
function M.builtin()
  local out = {}
  for _, name in ipairs(M.BUILTIN) do
    local f = require(name)
    f.builtin = true
    out[#out + 1] = f
  end
  for _, r in ipairs(registered) do
    r.format.builtin = true
    local at
    if r.before then
      for i, f in ipairs(out) do
        if f.id == r.before then
          at = i
          break
        end
      end
    end
    -- A format of BUILTIN with the same id is replaced in place.
    local same
    for i, f in ipairs(out) do
      if f.id == r.format.id then
        same = i
        break
      end
    end
    if same then
      out[same] = r.format
    elseif at then
      table.insert(out, at, r.format)
    else
      out[#out + 1] = r.format
    end
  end
  return out
end

--- `is_start` from a Lua pattern.
---@param pattern string
---@return fun(line: string): boolean
local function starts_with(pattern)
  return function(line)
    return line:find(pattern) ~= nil
  end
end

--- Default detection: the share of non-empty head lines that start an entry;
--- `START_CONFIDENCE` from half of them on.
---@param is_start fun(line: string): boolean
---@return fun(head: string[]): number
local function detect_by_start(is_start)
  return function(head)
    local seen, hits = 0, 0
    for _, line in ipairs(head) do
      if line ~= "" then
        seen = seen + 1
        if is_start(line) then
          hits = hits + 1
        end
      end
    end
    if seen == 0 or hits / seen < 0.5 then
      return 0
    end
    return M.START_CONFIDENCE
  end
end

--- Default parse: the start line is the text, the continuation lines the body;
--- `time` and `level` patterns, when given, fill the time and the level.
---@param spec Lib.Logview.FormatSpec
---@return fun(raw: Lib.Logview.RawEntry, ctx?: Lib.Logview.ParseCtx): Lib.Logview.Entry
local function parse_by_patterns(spec)
  return function(raw, ctx)
    ---@type Lib.Logview.Entry
    local e = { src = raw.src, src_end = raw.src_end, kind = "", text = raw.head }
    if spec.time then
      local stamp = raw.head:match(spec.time)
      local ms, info
      if stamp then
        ms, info = time.parse(stamp, { filename = ctx and ctx.filename })
      end
      if ms then
        e.t_ms = ms
        e.offset_min = type(info) == "table" and info.zone and info.offset_min or nil
        e.time = time.format(ms, "time", e.offset_min)
      end
    end
    if spec.level then
      local word = raw.head:match(spec.level)
      e.level = M.level_of(word)
      if e.level then
        e.kind = e.level:sub(1, 3):upper()
      end
    end
    if #raw.cont > 0 then
      local srcs = {}
      for i = 1, #raw.cont do
        srcs[i] = raw.src + i
      end
      e.body =
        { { kind = "lines", label = "lines", src = raw.src + 1, value = raw.cont, srcs = srcs } }
    end
    return e
  end
end

--- Whether a value is a usable Lua pattern (`string.find` would raise otherwise).
---@param pattern any
---@return boolean
local function valid_pattern(pattern)
  return type(pattern) == "string" and pcall(string.find, "", pattern)
end

--- One spec checked and completed into a format.
---@param spec table
---@param base Lib.Logview.Format|nil  the registered format with the same id
---@return Lib.Logview.Format|nil format
---@return string|nil issue
local function compile(spec, base)
  local f = {}
  for k, v in pairs(base or {}) do
    f[k] = v
  end
  for k, v in pairs(spec) do
    f[k] = v
  end
  for _, field in ipairs({ "start", "time", "level" }) do
    if spec[field] ~= nil and not valid_pattern(spec[field]) then
      return nil, ("%s: not a Lua pattern"):format(field)
    end
  end
  local functions = { "detect", "is_start", "parse", "finish", "header", "sections", "stream" }
  for _, field in ipairs(functions) do
    if spec[field] ~= nil and type(spec[field]) ~= "function" then
      return nil, ("%s: not a function"):format(field)
    end
  end
  if spec.start and not spec.is_start then
    f.is_start = starts_with(spec.start)
  end
  if type(f.is_start) ~= "function" then
    return nil, "needs `start` (a Lua pattern) or `is_start` (a function)"
  end
  if type(f.detect) ~= "function" then
    f.detect = detect_by_start(f.is_start)
  end
  if type(f.parse) ~= "function" then
    f.parse = parse_by_patterns({ id = f.id, time = f.time, level = f.level })
  end
  f.label = type(f.label) == "string" and f.label or f.id
  f.builtin = false
  f.enabled = nil
  f.start, f.time, f.level = nil, nil, nil
  return f
end

--- The formats of the register: the config's own first, then the registered
--- ones (each possibly changed by a spec of its id), without the disabled ones.
---@param specs Lib.Logview.FormatSpec[]|nil  the config's format specs
---@param opts? { where?: string }  how the issues name the specs (default `formats`: `formats[2] (myapp): …`)
---@return Lib.Logview.Format[] formats
---@return string[] issues  one sentence per spec left out
function M.resolve(specs, opts)
  local name = opts and opts.where or "formats"
  local builtins = M.builtin()
  local by_id = {}
  for _, f in ipairs(builtins) do
    by_id[f.id] = f
  end

  local issues, own, override, disabled = {}, {}, {}, {}
  local first_at = {} ---@type table<string, integer>  spec index of each id seen
  if specs ~= nil and type(specs) ~= "table" then
    issues[1] = name .. ": not a list of formats"
    specs = {}
  end
  for i, spec in ipairs(specs or {}) do
    local where = ("%s[%d]"):format(name, i)
    if type(spec) ~= "table" then
      issues[#issues + 1] = where .. ": not a table"
    elseif type(spec.id) ~= "string" or spec.id == "" or spec.id == "raw" then
      issues[#issues + 1] = where .. ': needs an `id` (a string other than "raw")'
    elseif first_at[spec.id] then
      -- Two entries for one id: which one wins would be an accident of the order.
      issues[#issues + 1] = ("%s (%s): the id is already used by %s[%d]"):format(
        where,
        spec.id,
        name,
        first_at[spec.id]
      )
    else
      first_at[spec.id] = i
      if spec.enabled == false then
        disabled[spec.id] = true
      else
        local f, issue = compile(spec, by_id[spec.id])
        if not f then
          issues[#issues + 1] = ("%s (%s): %s"):format(where, spec.id, issue)
        elseif by_id[spec.id] then
          override[spec.id] = f
        else
          own[#own + 1] = f
        end
      end
    end
  end

  local out = {}
  for _, f in ipairs(own) do
    if not disabled[f.id] then
      out[#out + 1] = f
    end
  end
  for _, f in ipairs(builtins) do
    if not disabled[f.id] then
      out[#out + 1] = override[f.id] or f
    end
  end
  return out, issues
end

---@type { specs: any, generation: integer, formats: Lib.Logview.Format[], issues: string[] }|nil
local cache

--- `resolve`, kept until the specs table or the register changes.
---@param specs? Lib.Logview.FormatSpec[]
---@return Lib.Logview.Format[] formats
---@return string[] issues
function M.list(specs)
  if not cache or cache.specs ~= specs or cache.generation ~= generation then
    local formats, issues = M.resolve(specs)
    cache = { specs = specs, generation = generation, formats = formats, issues = issues }
  end
  return cache.formats, cache.issues
end

--- The format with the highest confidence for a file, or `raw`.
---@param lines string[]  the file's lines
---@param filename string
---@param list? Lib.Logview.Format[]  the formats to choose from (default `list()`)
---@return Lib.Logview.Format format
---@return boolean known  false when `raw` was the answer
---@return number confidence  of the format; for `raw` the best score seen
function M.detect(lines, filename, list)
  local best, confidence = detect_mod.best(lines, filename, list or (M.list()))
  if best then
    return best, true, confidence
  end
  return M.raw, false, confidence
end

--- Every format's confidence for a file, the highest first.
---@param lines string[]
---@param filename string
---@param list? Lib.Logview.Format[]  default `list()`
---@return Lib.Logview.Score[]
function M.scores(lines, filename, list)
  return detect_mod.scores(lines, filename, list or (M.list()))
end

return M
