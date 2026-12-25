---@module 'lib.nvim.model_rule'
--- The general rule about AI models of this machine: what a person wrote in plain words ("prefer Opus, no Fable"), in
--- one file every tool of the family reads, with or without ai-desktop running.
---
--- `<home>/.local/share/ai-family/model-rule.json`, or the file `AI_MODEL_RULE_FILE` names. Not below AppData on
--- purpose: an app from a Windows package gets its own copy of what it writes there, and no other program sees it.
---
--- Only the text is kept, never what was read from it, so the two cannot disagree. `lib.lua.model_rule` reads the text.
--- No file is no rule. A file that is there and cannot be read is not "no rule": every model in the cloud is asked
--- about until it is repaired (`state = "unreadable"`).
---
---```lua
--- local model_rule = require("lib.nvim.model_rule")
---
--- local now = model_rule.read()
--- if require("lib.lua.model_rule").decide(now.rule, "fable") ~= "ok" then ... end
---
--- local ok, err = model_rule.write("prefer Opus", { by = "tasks", expect = now.etag })
---```
---@see lib.lua.model_rule

require("lib.nvim.model_rule.@types")

local core = require("lib.lua.model_rule")
local etag = require("lib.nvim.fs.etag")
local json = require("lib.nvim.json")
local fs_json = require("lib.nvim.fs.json")
local read_file = require("lib.nvim.fs.read")
local utf8 = require("lib.lua.strings.utf8")
local strip_bom = require("lib.lua.strings.core").strip_bom

local uv = vim.uv or vim.loop

local M = {}

M.SCHEMA = 1
---The longest text, in bytes: a rule, not a document.
M.MAX_TEXT = 2000

---The file of the rule.
---@return string|nil path nil when neither the variable nor a home folder is there
function M.path()
  local named = vim.env.AI_MODEL_RULE_FILE
  if type(named) == "string" and vim.trim(named) ~= "" then
    return (vim.trim(named):gsub("\\", "/"))
  end
  local home = uv.os_homedir()
  if not home or home == "" then
    return nil
  end
  return (home:gsub("\\", "/"):gsub("/+$", "")) .. "/.local/share/ai-family/model-rule.json"
end

---Why this text is no rule to keep, or nil.
---@param text any
---@return string|nil
local function refused(text)
  if type(text) ~= "string" then
    return "the text of the rule is not a string"
  end
  if #text > M.MAX_TEXT then
    return ("the text of the rule is longer than %d bytes"):format(M.MAX_TEXT)
  end
  if text:find("[%z\1-\8\11-\31\127]") then
    return "the text of the rule holds a control character"
  end
  if utf8.scrub(text) ~= text then
    return "the text of the rule is not UTF-8"
  end
  return nil
end

---@param path string|nil
---@param err string
---@param tag string|nil
---@return Lib.ModelRule.State
local function unreadable(path, err, tag)
  return {
    state = "unreadable",
    path = path,
    text = "",
    rule = core.unreadable(),
    err = err,
    etag = tag or "",
  }
end

---The rule as it is now. Reads the file at every call: the text may have changed since.
---@param path? string defaults to `path()`
---@return Lib.ModelRule.State
function M.read(path)
  path = path or M.path()
  if not path then
    return { state = "none", text = "", rule = core.parse(""), etag = "" }
  end
  local stat, stat_err, code = uv.fs_stat(path)
  if not stat then
    if code == "ENOENT" or code == "ENOTDIR" then
      return { state = "none", path = path, text = "", rule = core.parse(""), etag = "" }
    end
    return unreadable(path, tostring(stat_err))
  end
  if stat.type ~= "file" then
    return unreadable(path, "not a file")
  end
  local raw, read_err = read_file(path)
  if not raw then
    return unreadable(path, tostring(read_err))
  end
  local tag = etag.of(raw)
  local doc, decode_err = json.decode((strip_bom(raw)))
  if type(doc) ~= "table" then
    return unreadable(path, "no JSON object: " .. tostring(decode_err), tag)
  end
  if doc.schema ~= M.SCHEMA then
    return unreadable(
      path,
      ("schema %s is not known here (%d is)"):format(tostring(doc.schema), M.SCHEMA),
      tag
    )
  end
  local problem = refused(doc.text)
  if problem then
    return unreadable(path, problem, tag)
  end
  return {
    state = vim.trim(doc.text) == "" and "none" or "ok",
    path = path,
    text = doc.text,
    rule = core.parse(doc.text),
    etag = tag,
    set_at = type(doc.set_at) == "string" and doc.set_at or nil,
    set_by = type(doc.set_by) == "string" and doc.set_by or nil,
  }
end

---Keep a new text; an empty one takes the rule away (and the file with it). With `expect` (the `etag` of a `read`)
---nothing is written when the file changed since: the caller shows the new state and asks again. A file that is there
---and cannot be read (broken, or of a newer program) is replaced only with its `expect`, never blindly.
---@param text string
---@param opts? { by?: string, expect?: string, path?: string }
---@return boolean ok
---@return string|nil err
---@return "changed"|"refused"|"failed"|nil reason
function M.write(text, opts)
  opts = opts or {}
  local problem = refused(text)
  if problem then
    return false, problem, "refused"
  end
  local path = opts.path or M.path()
  if not path then
    return false, "no home folder to keep the rule in", "failed"
  end
  local now = M.read(path)
  if opts.expect ~= nil and opts.expect ~= now.etag then
    return false, "the rule was changed meanwhile", "changed"
  end
  -- No tag: not even the bytes could be read, so nobody can have seen what would be lost.
  if now.state == "unreadable" and (opts.expect == nil or now.etag == "") then
    return false, "the rule there cannot be read: " .. tostring(now.err), "refused"
  end
  text = vim.trim(text)
  if text == "" then
    if now.state == "none" and now.etag == "" then
      return true
    end
    local ok, err = uv.fs_unlink(path)
    if not ok then
      return false, tostring(err), "failed"
    end
    return true
  end
  local ok, err = fs_json.write(path, {
    schema = M.SCHEMA,
    text = text,
    set_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    set_by = opts.by,
  })
  if not ok then
    return false, err, "failed"
  end
  return true
end

---@type Lib.ModelRuleFile
return M
