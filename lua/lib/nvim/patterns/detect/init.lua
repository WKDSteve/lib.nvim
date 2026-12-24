---@module 'lib.nvim.patterns.detect'
--- Find design patterns in Lua code, including the ones that were built by hand instead of taken from
--- lib.nvim. Read-only: it reports, it never changes a file.
---
--- Three levels of certainty (the catalogue is the "Detection signals" table of docs/patterns.md):
---
---   * **certain**: the file `require`s the lib.nvim module of the pattern (`uses_lib = true`, confidence 1);
---   * **structure**: a Tree-sitter query-style walk over the Lua tree finds the shape of the pattern
---     (`register*` that stores into a table another function reads; a timer restarted after a stop, ...);
---   * **pre-filter**: a text pattern only decides which detectors run on a file. It never makes a finding.
---
--- A file that requires the lib module of a pattern is taken as using it: no structural finding of the same
--- pattern is reported for that file (a wrapper around `lib.nvim.registry` is not a second registry).
---
--- ```lua
--- local detect = require("lib.nvim.patterns.detect")
---
--- local findings = detect.scan("path/to/repo")
--- for _, f in ipairs(findings) do
---   print(f.path, f.line, f.pattern, f.confidence, f.uses_lib)
--- end
--- ```

local M = {}

---@class Lib.Patterns.Detect.Finding
---@field pattern string       # "registry"|"debounce"|"event_bus"|"retry_backoff"|"state_machine"|"memoize"
---@field path string          # relative to the scanned root, `/` separators
---@field line integer         # 1-based
---@field confidence number    # 0..1; 1 only for a `require` of the lib module
---@field uses_lib boolean     # true: the file uses the lib.nvim module; false: hand-built
---@field module? string       # uses_lib: the lib.nvim module that was required
---@field variant? string      # e.g. debounce: "trailing"|"generation"|"throttle"; memoize: "ttl"
---@field symbol? string       # the function or variable the finding keys on
---@field reason string        # one sentence: why this is a finding

---@class Lib.Patterns.Detect.Opts
---@field patterns? string[]        # only these patterns (default: all)
---@field min_confidence? number    # drop findings below this (default 0)
---@field exclude? string[]         # more directory names to skip
---@field max_bytes? integer        # skip files larger than this (default 1 MiB)
---@field path? string             # scan_source: the path reported on the findings (default "")

---@class Lib.Patterns.Detect.Stats
---@field files integer    # Lua files seen
---@field parsed integer   # files that were parsed (a pre-filter hit)
---@field skipped integer  # too large, unreadable or not parseable

--- Pattern -> the lib.nvim modules that provide it (certain level). One list, also the pattern order.
---@type { name: string, modules: string[] }[]
local CATALOG = {
  { name = "registry", modules = { "lib.nvim.registry" } },
  { name = "debounce", modules = { "lib.nvim.debounce", "lib.nvim.patterns.throttle" } },
  { name = "event_bus", modules = { "lib.lua.patterns.event_bus", "lib.nvim.hooks" } },
  { name = "retry_backoff", modules = { "lib.nvim.patterns.retry_backoff" } },
  {
    name = "state_machine",
    modules = { "lib.lua.patterns.state_machine", "lib.lua.patterns.state" },
  },
  { name = "memoize", modules = { "lib.lua.memo", "lib.nvim.cache" } },
}

--- Text pre-filters (plain `find` patterns, any one is enough). They only choose which detectors run.
local PREFILTER = {
  registry = { "register" },
  debounce = { "new_timer", "defer_fn", ".now", "hrtime", "os.clock" },
  event_bus = { ".on", ":on", "subscribe", "listen", "emit" },
  retry_backoff = { "retr", "attempt", "backoff", "reconnect", "tries" },
  state_machine = { "state", "phase", "status", "stage", "mode", "from" },
  memoize = { "cache", "memo", "ttl", "expires" },
}

local SKIP_DIRS = {
  [".git"] = true,
  [".deps"] = true,
  [".claude"] = true,
  node_modules = true,
  TESTS = true,
  tests = true,
  target = true,
}

---@type boolean|nil
local parser_ok

---@return boolean
local function have_parser()
  if parser_ok == nil then
    parser_ok = pcall(vim.treesitter.language.add, "lua")
  end
  return parser_ok
end

---The patterns this detector knows, in report order.
---@return { name: string, modules: string[] }[]
function M.patterns()
  return vim.deepcopy(CATALOG)
end

---@param src string
---@param needles string[]
---@return boolean
local function prefilter_hit(src, needles)
  for _, n in ipairs(needles) do
    if src:find(n, 1, true) then
      return true
    end
  end
  return false
end

---Every `require("x")` / `pcall(require, "x")` of the file: module name -> line of the first one.
---@param src string
---@param root Lib.Patterns.Detect.Node
---@return table<string, integer>
local function requires_of(src, root)
  local out = {}
  local function visit(n)
    if n:type() == "function_call" then
      local nm = n:field("name")[1]
      local args = n:field("arguments")[1]
      if nm and args then
        local callee = vim.treesitter.get_node_text(nm, src)
        local str
        if callee == "require" then
          str = args:named_child(0)
        elseif callee == "pcall" and args:named_child(0) then
          if vim.treesitter.get_node_text(args:named_child(0), src) == "require" then
            str = args:named_child(1)
          end
        end
        if str and str:type() == "string" then
          local content = str:field("content")[1]
          local mod = content and vim.treesitter.get_node_text(content, src)
          if mod and out[mod] == nil then
            out[mod] = (n:range()) + 1
          end
        end
      end
    end
    for i = 0, n:named_child_count() - 1 do
      visit(n:named_child(i))
    end
  end
  visit(root)
  return out
end

---@param required table<string, integer>
---@param module string
---@return string?, integer?  # the required name (`module` or a submodule of it) and its line
local function required_module(required, module)
  local best, line
  for name, l in pairs(required) do
    if name == module or name:sub(1, #module + 1) == module .. "." then
      if line == nil or l < line then
        best, line = name, l
      end
    end
  end
  return best, line
end

---@param opts Lib.Patterns.Detect.Opts?
---@return table<string, true>?
local function wanted(opts)
  if not (opts and opts.patterns) then
    return nil
  end
  local set = {}
  for _, p in ipairs(opts.patterns) do
    set[p] = true
  end
  return set
end

---Findings for the source text of ONE Lua file.
---
---Returns `nil, reason` when no Lua parser is available or the text does not parse into a tree; a file
---with syntax errors is still scanned (Tree-sitter recovers), so half-typed code does not hide findings.
---@param src string
---@param opts? Lib.Patterns.Detect.Opts
---@return Lib.Patterns.Detect.Finding[]|nil, string?
function M.scan_source(src, opts)
  opts = opts or {}
  if type(src) ~= "string" then
    return nil, "source must be a string"
  end
  if not have_parser() then
    return nil, "no lua tree-sitter parser"
  end
  local want = wanted(opts)
  local okp, parser = pcall(vim.treesitter.get_string_parser, src, "lua")
  if not okp then
    return nil, "cannot create a lua parser"
  end
  local okt, trees = pcall(function()
    return parser:parse()
  end)
  local tree = okt and trees and trees[1]
  if not tree then
    return nil, "parse failed"
  end
  local root = tree:root()
  local path = opts.path or ""
  local min = opts.min_confidence or 0

  local detectors = require("lib.nvim.patterns.detect.detectors")
  local required = requires_of(src, root)
  local ctx
  local out = {}
  for _, entry in ipairs(CATALOG) do
    if not want or want[entry.name] then
      local used, used_line
      for _, module in ipairs(entry.modules) do
        local name, line = required_module(required, module)
        if name and (used_line == nil or line < used_line) then
          used, used_line = module, line
        end
      end
      if used then
        out[#out + 1] = {
          pattern = entry.name,
          path = path,
          line = used_line,
          confidence = 1,
          uses_lib = true,
          module = used,
          reason = ("requires `%s`"):format(used),
        }
      elseif prefilter_hit(src, PREFILTER[entry.name]) then
        ctx = ctx or detectors.context(src, root)
        for _, hit in ipairs(detectors[entry.name](ctx)) do
          if hit.confidence >= min then
            hit.path = path
            hit.uses_lib = false
            out[#out + 1] = hit
          end
        end
      end
    end
  end
  table.sort(out, function(a, b)
    if a.line ~= b.line then
      return a.line < b.line
    end
    return a.pattern < b.pattern
  end)
  return out
end

---Findings for one file on disk (`path` is reported as given).
---@param path string
---@param opts? Lib.Patterns.Detect.Opts
---@return Lib.Patterns.Detect.Finding[]|nil, string?
function M.scan_file(path, opts)
  local f, err = io.open(path, "rb")
  if not f then
    return nil, tostring(err)
  end
  local src = f:read("*a")
  f:close()
  local o = vim.tbl_extend("force", {}, opts or {}, { path = path })
  return M.scan_source(src, o)
end

---Walk `root` for `*.lua` files and report every finding, sorted by path and line.
---
---Skips `.git`, `.deps`, `.claude`, `node_modules`, `TESTS`, `tests` and `target` (and `opts.exclude`):
---a test file builds patterns on purpose and is not a finding. Returns `nil, reason` when `root` is not a
---directory or no Lua parser exists; otherwise the findings and the scan statistics.
---@param root string
---@param opts? Lib.Patterns.Detect.Opts
---@return Lib.Patterns.Detect.Finding[]|nil, Lib.Patterns.Detect.Stats|string
function M.scan(root, opts)
  opts = opts or {}
  if type(root) ~= "string" or vim.fn.isdirectory(root) ~= 1 then
    return nil, "not a directory: " .. tostring(root)
  end
  if not have_parser() then
    return nil, "no lua tree-sitter parser"
  end
  local skip = vim.deepcopy(SKIP_DIRS)
  for _, d in ipairs(opts.exclude or {}) do
    skip[d] = true
  end
  local max_bytes = opts.max_bytes or 1048576
  root = root:gsub("[/\\]+$", "")

  ---@type Lib.Patterns.Detect.Stats
  local stats = { files = 0, parsed = 0, skipped = 0 }
  local findings = {}
  -- not `vim.fs.dir`: it expands `$NAME` in `root` and lists another folder
  local files = require("lib.nvim.fs.collect_recursive").files(root, {
    ignore = function(path, is_dir)
      return is_dir and skip[vim.fs.basename(path)] == true
    end,
  })
  for _, full in ipairs(files) do
    local rel = full:sub(#root + 2)
    if rel:match("%.lua$") then
      stats.files = stats.files + 1
      local st = vim.uv.fs_stat(full)
      if not st or st.size > max_bytes then
        stats.skipped = stats.skipped + 1
      else
        local found = M.scan_file(full, opts)
        if found then
          stats.parsed = stats.parsed + 1
          for _, f in ipairs(found) do
            f.path = rel:gsub("\\", "/")
            findings[#findings + 1] = f
          end
        else
          stats.skipped = stats.skipped + 1
        end
      end
    end
  end
  table.sort(findings, function(a, b)
    if a.path ~= b.path then
      return a.path < b.path
    end
    if a.line ~= b.line then
      return a.line < b.line
    end
    return a.pattern < b.pattern
  end)
  return findings, stats
end

return M
