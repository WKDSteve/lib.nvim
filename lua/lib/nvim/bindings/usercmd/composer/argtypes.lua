---@module 'lib.nvim.bindings.usercmd.composer.argtypes'
--- Argument-type registry: each type carries BOTH validation and completion, so
--- a route's arg schema drives coercion (dispatch) and `<Tab>` (completion) from
--- one definition. Coercion reuses `lib.nvim.normalize.validators`; PATH/DIR/FILE
--- completion is `lib.nvim.fs.complete_path`, which takes names literally.

local validators = require("lib.nvim.normalize.validators")
local is_dir = require("lib.nvim.fs.is_dir")
local expand_path = require("lib.nvim.cross.fs.expand_path")
local roots = require("lib.nvim.fs.roots")
local complete_path = require("lib.nvim.fs.complete_path")
local path_core = require("lib.nvim.fs.complete_path.core")
local literal = require("lib.nvim.fs.literal")
local is_windows = require("lib.nvim.cross.platform.is_windows")
local tokens = require("lib.nvim.bindings.usercmd.composer.tokens")

local M = {}

---@type table<string, Lib.UserCmd.Composer.TypeDef>
local REGISTRY = {}

local prefix = require("lib.nvim.bindings.usercmd.prefix")
M.prefix = prefix

--- Register (or override) an argument type.
---@param name string
---@param def Lib.UserCmd.Composer.TypeDef
function M.register(name, def)
  assert(
    type(name) == "string" and name ~= "",
    "composer.argtypes: type name must be a non-empty string"
  )
  assert(
    type(def) == "table" and type(def.validate) == "function",
    "composer.argtypes: type def needs a validate(raw, spec) function"
  )
  REGISTRY[name] = def
end

--- Look up a type def; falls back to STRING for unknown names.
---@param name string|nil
---@return Lib.UserCmd.Composer.TypeDef
function M.get(name)
  return REGISTRY[name or "STRING"] or REGISTRY.STRING
end

--- Validate a raw token against an arg spec (honoring `enum` first).
---@param raw string
---@param spec Lib.UserCmd.Composer.TypedSpec
---@return boolean ok, any value, string|nil err
function M.validate(raw, spec)
  if spec.enum then
    -- Case-insensitive, normalizing to the canonical member — forgiving for
    -- hand-typed commands; completion still offers the exact-case members.
    local v = validators.to_enum(raw, spec.enum, true)
    if v == nil then
      return false, nil, ("expected one of %s"):format(table.concat(spec.enum, "|"))
    end
    return true, v, nil
  end
  return M.get(spec.type).validate(raw, spec)
end

--- Completion candidates for an arg spec (honoring `enum` first).
---
--- `cmd_line` is the whole command line as Neovim handed it to the completion
--- callback. Built-in types ignore it; a custom type that has to know what was
--- already typed before this slot (a nested router that dispatches on earlier
--- tokens, say) reads it instead of guessing from `arg_lead` alone. It is nil
--- when the caller has no command line to give: flag/kv *value* completion, and
--- direct calls from tests.
---@param arg_lead string
---@param spec Lib.UserCmd.Composer.TypedSpec
---@param cmd_line? string
---@return string[]
function M.complete(arg_lead, spec, cmd_line)
  if spec.enum then
    return prefix(spec.enum, arg_lead)
  end
  local def = M.get(spec.type)
  if def.complete then
    return def.complete(arg_lead, spec, cmd_line)
  end
  return {}
end

--- The types whose candidates are file names, taken as they are on disk.
local PATH_TYPES = { PATH = true, DIR = true, FILE = true }

---@param spec Lib.UserCmd.Composer.TypedSpec
---@return boolean  # its candidates are file names
function M.is_path(spec)
  return not spec.enum and PATH_TYPES[spec.type] == true
end

--- The path a lead stands for where an earlier completion escaped it: one with an escaped blank
--- (`my\ dir/`) or a UNC path with its first backslash doubled (`\\\srv\share\\`). Anything else is as
--- typed (`\\server\share`).
---@param lead string
---@param quotes? boolean  # the verb's `spec.quotes`
---@return string
function M.path_lead(lead, quotes)
  local escaped_unc = lead:find("^\\\\\\") ~= nil
  if not escaped_unc and not lead:find("\\[ \t]") then
    return lead
  end
  if not escaped_unc and lead:find("^\\\\[^\\]") then
    return (lead:gsub("\\([ \t])", "%1"))
  end
  local parts = quotes and (tokens.split_quoted(lead)) or tokens.split_fargs(lead)
  return parts[1].value
end

--- `complete` for a slot of the command line: a file name with a blank (or a backslash that would be read
--- as an escape) is offered escaped, so that the line reads it back as that one value. Every other type
--- hands over what its completer says.
---@param arg_lead string  # as typed, possibly escaped by an earlier completion
---@param spec Lib.UserCmd.Composer.TypedSpec
---@param cmd_line string|nil
---@param quotes? boolean  # the verb's `spec.quotes`
---@return string[]
function M.complete_token(arg_lead, spec, cmd_line, quotes)
  if not M.is_path(spec) then
    return M.complete(arg_lead, spec, cmd_line)
  end
  -- resolved before the listing, so a folder is read once
  local out = {}
  for i, value in ipairs(M.complete(M.path_lead(arg_lead, quotes), spec, cmd_line)) do
    out[i] = tokens.as_token(value, quotes)
  end
  return out
end

-- ── Built-in types ──────────────────────────────────────────────────────────

M.register("STRING", {
  validate = function(raw)
    return true, raw, nil
  end,
  complete = function(arg_lead, spec)
    return prefix(spec.values or {}, arg_lead)
  end,
})

M.register("INT", {
  validate = function(raw)
    local n = validators.to_int(raw)
    if n == nil then
      return false, nil, ("'%s' is not an integer"):format(raw)
    end
    return true, n, nil
  end,
})

M.register("FLOAT", {
  validate = function(raw)
    local n = validators.to_float(raw)
    if n == nil then
      return false, nil, ("'%s' is not a number"):format(raw)
    end
    return true, n, nil
  end,
})

local BOOL_WORDS = { "true", "false", "on", "off", "yes", "no" }
M.register("BOOL", {
  validate = function(raw)
    local b = validators.to_bool(raw)
    if b == nil then
      return false, nil, ("'%s' is not a boolean (true/false/on/off/yes/no)"):format(raw)
    end
    return true, b, nil
  end,
  complete = function(arg_lead)
    return prefix(BOOL_WORDS, arg_lead)
  end,
})

-- Path family. Validation is intentionally soft for PATH (accept any token —
-- the handler decides), strict for DIR/FILE. All three expand `~`, `$VAR`,
-- `${VAR}` and `%VAR%` before validating/returning, so e.g. `root=$REPOS_DIR`
-- resolves instead of failing "not a directory" on the literal token. A leading
-- reference to a named root (`lib.nvim.fs.roots`: `$NVIM_CONFIG_DIR`, an `extra`
-- root, ...) is resolved by the registry, also where no real environment
-- variable exists. A name that really is there comes first: in `/dir/$NAME/new.txt`
-- the folder `$NAME` of `/dir`, if it has one (`complete_path.core.resolve`), so a
-- candidate of the completion is taken as the file it was offered for.
---@internal
---@param path string
---@return boolean
local function exists(path)
  return (vim.uv or vim.loop).fs_stat(path) ~= nil
end

---@internal
---@param raw string
---@return string
local function typed_path(raw)
  return path_core.resolve(raw, { windows = is_windows(), exists = exists })
end

---@internal
--- `raw` as a path that passes `test`; nil when there is none. A path that is only there with every
--- variable expanded is found too, also beside a folder really called `$NAME`.
---@param raw string
---@param test fun(path: string): boolean
---@return string|nil
local function existing_path(raw, test)
  for _, resolve in ipairs({ typed_path, expand_path }) do
    local path = resolve(raw)
    if test(literal.absolute(path)) then
      return path
    end
  end
  return nil
end

---@internal
--- Complete a path lead typed by the user -- or inserted by an earlier completion.
---
--- A bare `$NA` completes the names of the known roots; everything else is
--- `lib.nvim.fs.complete_path`, which reads the names from the file system and takes them literally.
---@param arg_lead string
---@param kind "file"|"dir"
---@return string[]
local function path_completion(arg_lead, kind)
  local partial = arg_lead:match("^%$([%w_]*)$")
  if partial then
    local out = {}
    for _, name in ipairs(roots.names()) do
      if name:lower():sub(1, #partial) == partial:lower() then
        out[#out + 1] = "$" .. name .. "/"
      end
    end
    if #out > 0 then
      return out
    end
  end
  return complete_path(arg_lead, kind)
end

M.register("PATH", {
  validate = function(raw)
    return true, typed_path(raw), nil
  end,
  complete = function(arg_lead)
    return path_completion(arg_lead, "file")
  end,
})

M.register("DIR", {
  validate = function(raw)
    local path = existing_path(raw, is_dir)
    if not path then
      return false, nil, ("'%s' is not a directory"):format(raw)
    end
    return true, path, nil
  end,
  complete = function(arg_lead)
    return path_completion(arg_lead, "dir")
  end,
})

M.register("FILE", {
  validate = function(raw)
    local path = existing_path(raw, function(p)
      return vim.fn.filereadable(p) == 1
    end)
    if not path then
      return false, nil, ("'%s' is not a readable file"):format(raw)
    end
    return true, path, nil
  end,
  complete = function(arg_lead)
    return path_completion(arg_lead, "file")
  end,
})

M.register("BUFFER", {
  validate = function(raw)
    local n = validators.to_int(raw)
    if n and vim.api.nvim_buf_is_valid(n) then
      return true, n, nil
    end
    -- fall back to a name match
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(b) then
        local name = vim.api.nvim_buf_get_name(b)
        if name ~= "" and name:find(raw, 1, true) then
          return true, b, nil
        end
      end
    end
    return false, nil, ("no buffer matching '%s'"):format(raw)
  end,
  complete = function(arg_lead)
    local out = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(b) then
        local name = vim.api.nvim_buf_get_name(b)
        if name ~= "" then
          out[#out + 1] = vim.fn.fnamemodify(name, ":t")
        end
      end
    end
    return prefix(out, arg_lead)
  end,
})

-- Window ids are opaque numbers nobody memorizes, so completion offers the
-- live ones. Bare ids only: a `1000 (init.lua)` candidate would complete the
-- annotation into the command line too, and every consumer would have to strip
-- it back off. Mirrors BUFFER above, minus the name fallback -- windows have
-- no names to match against.
M.register("WINDOW", {
  validate = function(raw)
    local n = validators.to_int(raw)
    if n and vim.api.nvim_win_is_valid(n) then
      return true, n, nil
    end
    return false, nil, ("'%s' is not a valid window id"):format(raw)
  end,
  complete = function(arg_lead)
    local out = {}
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      out[#out + 1] = tostring(w)
    end
    return prefix(out, arg_lead)
  end,
})

return M
