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
---
--- Inside the editor `detect.scan_steps(root, opts, on_done)` does the same in slices (`detect.steps`).

local M = {}

---@class Lib.Patterns.Detect.Finding
---@field pattern string       # "registry"|"debounce"|"event_bus"|"retry_backoff"|"state_machine"|"memoize"|"strategy"
---@field path string          # relative to the scanned root, `/` separators
---@field line integer         # 1-based
---@field confidence number    # 0..1; 1 only for a `require` of the lib module
---@field uses_lib boolean     # true: the file uses the lib.nvim module; false: hand-built
---@field module? string       # uses_lib: the lib.nvim module that was required
---@field variant? string      # e.g. debounce: "trailing"|"generation"|"throttle"; memoize: "ttl"
---@field symbol? string       # the function or variable the finding keys on
---@field reason string        # one sentence: why this is a finding
---@field reader? { path: string, line: integer }  # registry read in another file: where (scan, scan_steps)

---@class Lib.Patterns.Detect.Opts
---@field patterns? string[]        # only these patterns (default: all)
---@field min_confidence? number    # drop findings below this (default 0)
---@field exclude? string[]         # more directory names to skip
---@field max_bytes? integer        # skip files larger than this (default 1 MiB)
---@field path? string             # scan_source: the path reported on the findings (default "")

---@class Lib.Patterns.Detect.Stats
---@field files integer    # Lua files seen
---@field parsed integer   # files that were parsed
---@field skipped integer  # too large, unreadable or not parseable

---@class Lib.Patterns.Detect.StepOpts : Lib.Patterns.Detect.Opts
---@field on_progress? fun(done: integer, total: integer, path: string)  # after each Lua file
---@field key? string        # a new scan discards the running one of the same key (default "default")
---@field budget_ms? number  # work of one slice before the editor gets its turn (default 5)
---@field defer? fun(fn: fun())  # how the next slice is scheduled (default `vim.schedule`)

---@class Lib.Patterns.Detect.Handle
---@field done boolean       # `on_done` has been called
---@field cancelled boolean  # cancelled or superseded: `on_done` will not be called
---@field cancel fun(self: Lib.Patterns.Detect.Handle)

---What a scan of one tree starts from.
---@class Lib.Patterns.Detect.Plan
---@field root string
---@field max_bytes integer
---@field walk table  # options of `lib.nvim.fs.collect_recursive`

---A parsed tree of Tree-sitter, as far as the scan needs it.
---@class Lib.Patterns.Detect.Tree
---@field root fun(self: Lib.Patterns.Detect.Tree): Lib.Patterns.Detect.Node

---A Tree-sitter parser, as far as the scan needs it.
---@class Lib.Patterns.Detect.Parser
---@field parse fun(self: Lib.Patterns.Detect.Parser, range?: boolean, on_parse?: fun(err?: string, trees?: Lib.Patterns.Detect.Tree[])): Lib.Patterns.Detect.Tree[]?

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
  { name = "strategy", modules = { "lib.lua.patterns.strategy" } },
}

--- Text pre-filters (plain `find` patterns, any one is enough). They only choose which detectors run.
local PREFILTER = {
  registry = { "register" },
  debounce = { "new_timer", "defer_fn", ".now", "hrtime", "os.clock" },
  event_bus = { ".on", ":on", "subscribe", "listen", "emit" },
  retry_backoff = { "retr", "attempt", "backoff", "reconnect", "tries" },
  state_machine = { "state", "phase", "status", "stage", "mode", "from" },
  memoize = { "cache", "memo", "ttl", "expires" },
  strategy = { "function" },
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
  require("lib.nvim.patterns.detect.detectors").walk(root, function(n)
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
  end)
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

---The order of findings: path, line, pattern. The rest only makes it total, so that two scans of the same
---tree answer in the same order (`table.sort` is not stable).
---@param a Lib.Patterns.Detect.Finding
---@param b Lib.Patterns.Detect.Finding
---@return boolean
local function before(a, b)
  if a.path ~= b.path then
    return a.path < b.path
  end
  if a.line ~= b.line then
    return a.line < b.line
  end
  if a.pattern ~= b.pattern then
    return a.pattern < b.pattern
  end
  return a.reason < b.reason
end

local findings_of

---@param src string
---@return Lib.Patterns.Detect.Tree?, string?
local function tree_of(src)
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
  return tree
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
  local tree, reason = tree_of(src)
  if not tree then
    return nil, reason
  end
  return findings_of(src, tree, opts)
end

---What the detectors find in a parsed file: the part of `scan_source` that a scan in steps shares.
---@param src string
---@param tree Lib.Patterns.Detect.Tree
---@param opts Lib.Patterns.Detect.Opts
---@return Lib.Patterns.Detect.Finding[]
function findings_of(src, tree, opts)
  local want = wanted(opts)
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
  table.sort(out, before)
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

---What a scan of a tree needs, checked once: `scan` and `scan_steps` start from the same plan.
---@param root string
---@param opts Lib.Patterns.Detect.Opts
---@return Lib.Patterns.Detect.Plan|nil, string?
local function plan_of(root, opts)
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
  root = root:gsub("[/\\]+$", "")
  ---@type Lib.Patterns.Detect.Plan
  return {
    root = root,
    max_bytes = opts.max_bytes or 1048576,
    walk = {
      ignore = function(path, is_dir)
        return is_dir and skip[path:match("[^/\\]+$")] == true
      end,
    },
  }
end

---@param plan Lib.Patterns.Detect.Plan
---@param full string  # a path the walk of `plan.root` returned
---@return string?  # the path of a Lua file relative to the root, with `/`; nil for any other file
local function lua_rel(plan, full)
  local rel = full:sub(#plan.root + 2)
  if rel:match("%.lua$") then
    return (rel:gsub("\\", "/"))
  end
end

---@param plan Lib.Patterns.Detect.Plan
---@param full string
---@return boolean  # false: too large or unreadable, the file counts as skipped
local function fits(plan, full)
  local st = vim.uv.fs_stat(full)
  return st ~= nil and st.size <= plan.max_bytes
end

---Add the findings of one file (nil: it could not be read or parsed) to the result of a tree.
---@param rel string
---@param found Lib.Patterns.Detect.Finding[]|nil
---@param findings Lib.Patterns.Detect.Finding[]
---@param stats Lib.Patterns.Detect.Stats
local function collect(rel, found, findings, stats)
  stats.files = stats.files + 1
  if not found then
    stats.skipped = stats.skipped + 1
    return
  end
  stats.parsed = stats.parsed + 1
  for _, f in ipairs(found) do
    f.path = rel
    findings[#findings + 1] = f
  end
end

---The options for one file of a tree: without the confidence floor, because the second pass over the tree
---can raise a finding over it.
---@param opts Lib.Patterns.Detect.Opts
---@return Lib.Patterns.Detect.Opts
local function per_file(opts)
  return vim.tbl_extend("force", {}, opts, { min_confidence = 0 })
end

---What follows the last file of a tree: connect the files (`detect.link`), apply the confidence floor, sort.
---@param plan Lib.Patterns.Detect.Plan
---@param files { full: string, rel: string }[]
---@param findings Lib.Patterns.Detect.Finding[]
---@param opts Lib.Patterns.Detect.Opts
---@param with_tree fun(src: string, fn: fun(root: Lib.Patterns.Detect.Node))
---@return Lib.Patterns.Detect.Finding[]
local function complete(plan, files, findings, opts, with_tree)
  require("lib.nvim.patterns.detect.link").run(plan, files, findings, with_tree)
  local min = opts.min_confidence or 0
  local kept = {}
  for _, f in ipairs(findings) do
    if f.uses_lib or f.confidence >= min then
      kept[#kept + 1] = f
    end
  end
  table.sort(kept, before)
  return kept
end

---Walk `root` for `*.lua` files and report every finding, sorted by path and line.
---
---A registry that nobody reads in its own file (0.6) is looked up in the other files of the tree; with a
---reader there it goes up to 0.9 and names the place in `reader`.
---
---Skips `.git`, `.deps`, `.claude`, `node_modules`, `TESTS`, `tests` and `target` (and `opts.exclude`):
---a test file builds patterns on purpose and is not a finding. Returns `nil, reason` when `root` is not a
---directory or no Lua parser exists; otherwise the findings and the scan statistics.
---
---Blocks until it is done, which takes seconds on a large tree: inside an editor use `scan_steps`.
---@param root string
---@param opts? Lib.Patterns.Detect.Opts
---@return Lib.Patterns.Detect.Finding[]|nil, Lib.Patterns.Detect.Stats|string
function M.scan(root, opts)
  opts = opts or {}
  local plan, reason = plan_of(root, opts)
  if not plan then
    return nil, reason or "cannot scan"
  end

  ---@type Lib.Patterns.Detect.Stats
  local stats = { files = 0, parsed = 0, skipped = 0 }
  local findings = {}
  -- not `vim.fs.dir`: it expands `$NAME` in `root` and lists another folder
  local files = require("lib.nvim.fs.collect_recursive").files(plan.root, plan.walk)
  local lua_files = {}
  local file_opts = per_file(opts)
  for _, full in ipairs(files) do
    local rel = lua_rel(plan, full)
    if rel then
      lua_files[#lua_files + 1] = { full = full, rel = rel }
      collect(rel, fits(plan, full) and M.scan_file(full, file_opts) or nil, findings, stats)
    end
  end
  findings = complete(plan, lua_files, findings, opts, function(src, fn)
    local tree = tree_of(src)
    if tree then
      fn(tree:root())
    end
  end)
  return findings, stats
end

---`scan` in steps, for a view inside the editor: it returns at once, no slice of it blocks for longer than
---about 10 ms, and `on_done(findings, stats)` gets what `scan` would have returned, in the same order.
---
---A second start discards the scan still running under the same `opts.key` (default: one for all), whose
---`on_done` is then never called; `handle:cancel()` does the same. A scan that fails ends with
---`on_done(nil, reason)`.
---@param root string
---@param opts Lib.Patterns.Detect.StepOpts?
---@param on_done fun(findings: Lib.Patterns.Detect.Finding[]|nil, stats: Lib.Patterns.Detect.Stats|string)
---@return Lib.Patterns.Detect.Handle|nil handle  # nil: nothing was started, see the second value
---@return string? reason
function M.scan_steps(root, opts, on_done)
  opts = opts or {}
  local plan, reason = plan_of(root, opts)
  if not plan then
    return nil, reason
  end
  return require("lib.nvim.patterns.detect.steps").start(plan, opts, on_done, {
    lua_rel = lua_rel,
    fits = fits,
    collect = collect,
    findings_of = findings_of,
    per_file = per_file,
    complete = complete,
  })
end

return M
