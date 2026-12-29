---@module 'lib.nvim.bindings.usercmd.composer'
--- Compose a route spec into ONE Neovim user command with subcommands,
--- `<Tab>` completion, and Markdown docs — all read from the same tree.
---
--- Turns the `:VerbFeatureA` / `:VerbFeatureB` anti-pattern into
--- `:Verb feature-a` / `:Verb feature-b` with completion and validation for
--- free.
---
---   local composer = require("lib.nvim.bindings.usercmd.composer")
---
---   composer.verb("Replace", {
---     desc    = "Text replacement operations",
---     default = function(ctx) require("replacer").replace_prompt() end,
---     routes  = {
---       { path = { "buffer" }, desc = "Replace within the current buffer",
---         run = function(ctx) require("replacer").buffer() end },
---       { path = { "surround" },
---         args = {
---           { name = "kind",   type = "STRING", enum = { "quote", "paren", "brace" } },
---           { name = "target", type = "STRING" },
---         },
---         desc = "Wrap TARGET with KIND surroundings",
---         run  = function(ctx) require("replacer").surround(ctx.args.kind, ctx.args.target) end },
---     },
---   })
---
---   composer.document()   -- write docs/BINDINGS/Usercmds.md for every verb

require("lib.nvim.bindings.usercmd.composer.@types")

local usercmd = require("lib.nvim.bindings.usercmd")
local tree = require("lib.nvim.bindings.usercmd.composer.tree")
local parse = require("lib.nvim.bindings.usercmd.composer.parse")
local complete = require("lib.nvim.bindings.usercmd.composer.complete")
local argtypes = require("lib.nvim.bindings.usercmd.composer.argtypes")
local docgen = require("lib.nvim.bindings.usercmd.composer.docgen")
local registry = require("lib.nvim.bindings.usercmd.composer.registry")
local did_you_mean = require("lib.nvim.bindings.usercmd.composer.did_you_mean")

local M = {}

---@internal
--- Build the deferred `{error, info}` notifier passed to `parse.dispatch` for
--- one verb. Deferring surfaces a bad-argument report as a clean notification
--- instead of a raw "Vim:… command error" traceback (the same technique
--- replacer.nvim uses); parse.lua stays synchronous/testable via its injected
--- notifier — only production registration wraps it.
---
--- composer is a single shared module required by every plugin that uses it
--- (30+ repos), so there is no one "the" prefix to notify under. Each verb
--- gets its own notifier prefixed with `spec.notify_prefix`, defaulting to
--- the verb's own name (e.g. `:Gopath` -> "[Gopath]") — in virtually every
--- consumer that already identifies the owning plugin with zero setup, since
--- one verb per plugin is the norm. Override `notify_prefix` explicitly when
--- it doesn't (e.g. several verbs from one plugin that should share a
--- prefix).
---@param name string
---@param spec Lib.UserCmd.Composer.Spec
---@param root Lib.UserCmd.Composer.Node
---@return { error: fun(msg), info: fun(msg), help: fun(tokens: string[], reason: string|nil, fallback: fun(), opts: table|nil): boolean }
local function make_deferred_notify(name, spec, root)
  local notify = require("lib.nvim.notify").create(spec.notify_prefix or ("[" .. name .. "]"))
  return {
    error = function(msg)
      vim.schedule(function()
        notify.error(msg)
      end)
    end,
    info = function(msg)
      vim.schedule(function()
        notify.info(msg)
      end)
    end,
    -- Opt-in help float in place of the usage text. Read on every call (the
    -- setup may come after the verb) and false while the verb is off.
    help = function(tokens, reason, fallback, opts)
      return require("lib.nvim.bindings.usercmd.composer.help").on_dispatch(
        name,
        spec,
        root,
        tokens,
        reason,
        fallback,
        opts
      )
    end,
  }
end

---@internal
--- Whether the command should accept the bang form: explicit spec.bang wins,
--- otherwise true iff any route opts into it.
---@param spec Lib.UserCmd.Composer.Spec
---@return boolean
local function wants_bang(spec)
  if spec.bang ~= nil then
    return spec.bang and true or false
  end
  for _, route in ipairs(spec.routes or {}) do
    if route.bang then
      return true
    end
  end
  return false
end

---@internal
--- Whether the command should accept a range: explicit spec.range wins,
--- otherwise the first route to opt in wins (nvim_create_user_command's
--- `range` is a single command-level option, not per-route — a mix of
--- boolean `true` and an explicit count across routes can't both apply, so
--- the first non-nil route.range found is used as-is).
---@param spec Lib.UserCmd.Composer.Spec
---@return boolean|integer|nil
local function wants_range(spec)
  if spec.range ~= nil then
    return spec.range
  end
  for _, route in ipairs(spec.routes or {}) do
    if route.range ~= nil then
      return route.range
    end
  end
  return nil
end

---@internal
--- Whether the command should accept a `:N Verb` count prefix: explicit
--- spec.count wins, otherwise the first route to opt in wins (same
--- single-command-level-option reasoning as wants_range — nvim_create_user_command
--- has one `count`, not one per route).
---@param spec Lib.UserCmd.Composer.Spec
---@return integer|nil
local function wants_count(spec)
  if spec.count ~= nil then
    return spec.count
  end
  for _, route in ipairs(spec.routes or {}) do
    if route.count ~= nil then
      return route.count
    end
  end
  return nil
end

---@internal
--- Build a handle for a registered verb.
---@param name string
---@param spec Lib.UserCmd.Composer.Spec
---@param root Lib.UserCmd.Composer.Node
---@return Lib.UserCmd.Composer.Handle
local function make_handle(name, spec, root)
  local handle = {}

  function handle:name()
    return name
  end

  function handle:spec()
    return spec
  end

  --- Write docs for THIS verb only.
  ---@param path? string
  ---@return boolean ok, string|nil err
  function handle:document(path)
    return docgen.write(
      { { name = name, spec = spec, root = root } },
      path or registry.docs.path,
      registry.docs.mode
    )
  end

  --- Pre-flight check for THIS verb's routes: does every `run` resolve, and
  --- does each declared `route.check` pass?
  ---@return Lib.UserCmd.Composer.CheckResult[]
  function handle:check()
    return require("lib.nvim.bindings.usercmd.composer.check").results(root, name, spec)
  end

  return handle
end

---@internal
--- Where the verb was declared, for `usercmd.create`'s registry.
---
--- `create` records `caller_site(3)` by default, which for a verb is always
--- one line of THIS file: the composer creates the command on the caller's
--- behalf. That is precisely the case `create`'s `src` option was added for,
--- and nothing ever passed it -- measured in one real session, 12 of 139
--- records pointed at `composer/init.lua` instead of at their owner, and a
--- consumer asking "who registers `:Lsp`?" got the library back.
---
--- Walked, not counted: `register` is reached from `M.verb(name, spec)` AND
--- from `builder:build()`, so no single stack level is right for both, and
--- another wrapper layer would move it again without anything failing. The
--- first frame outside this file is the declaration, whichever path got here.
---@return string
local function declaration_site()
  local self_src = debug.getinfo(1, "S").source
  for level = 2, 12 do
    local info = debug.getinfo(level, "Sl")
    if not info then
      break
    end
    if info.source ~= self_src then
      return ("%s:%d"):format((info.source or "?"):gsub("^@", ""), info.currentline or -1)
    end
  end
  return "?"
end

---@internal
--- Build the route tree, register the user command, record the verb.
---@param name string
---@param spec Lib.UserCmd.Composer.Spec
---@return Lib.UserCmd.Composer.Handle
local function register(name, spec)
  assert(type(name) == "string" and name ~= "", "composer.verb: name must be a non-empty string")
  spec.routes = spec.routes or {}

  local root = tree.build(spec.routes, spec.families)
  local deferred = make_deferred_notify(name, spec, root)

  local handler = function(opts)
    return parse.dispatch(name, spec, root, opts, deferred)
  end

  usercmd.create(name, handler, {
    nargs = "*",
    bang = wants_bang(spec),
    range = wants_range(spec),
    count = wants_count(spec),
    buffer = spec.buffer,
    complete = complete.make(function()
      return root
    end, function()
      -- Asked per call: a verb that reads its quotes itself (`spec.quotes`)
      -- has them counted as one token by `<Tab>`, like the help float does.
      return spec.quotes == true
    end),
    desc = spec.desc or ("composer verb :" .. name),
    -- `spec.src` first: the composer walks past itself, but a consumer's own
    -- wrapper around `verb()` has the same problem one layer further out and
    -- needs a way to say so.
    src = spec.src or declaration_site(),
  })

  local handle = make_handle(name, spec, root)
  registry.add(name, handle)
  did_you_mean.attach()
  return handle
end

---@internal
--- Fluent builder — accumulates a spec, registers on `:build()`.
---@param name string
---@return table
local function make_builder(name)
  ---@type Lib.UserCmd.Composer.Spec
  local spec = { routes = {} }
  local builder = {}

  function builder:desc(s)
    spec.desc = s
    return self
  end

  function builder:default(fn)
    spec.default = fn
    return self
  end

  function builder:bang(v)
    spec.bang = (v ~= false)
    return self
  end

  function builder:range(v)
    spec.range = (v == nil) and true or v
    return self
  end

  --- Accept a :N Verb count prefix, defaulting to `v` (default 0) when omitted.
  function builder:count(v)
    spec.count = (v == nil) and 0 or v
    return self
  end

  --- Refuse surplus words on every route of the verb (a route's own `strict` wins).
  function builder:strict(v)
    spec.strict = (v ~= false)
    return self
  end

  --- Register buffer-locally: true = current buffer, or an explicit bufnr.
  function builder:buffer(v)
    spec.buffer = (v == nil) and true or v
    return self
  end

  --- Add a route. `path` may be a string ("surround quote") or a token array.
  ---@param path string|string[]
  ---@param opts { args?: table, run: any, desc?: string, bang?: boolean, range?: boolean|integer }
  function builder:route(path, opts)
    local tokens = path
    if type(path) == "string" then
      tokens = {}
      for tok in path:gmatch("%S+") do
        tokens[#tokens + 1] = tok
      end
    end
    spec.routes[#spec.routes + 1] = vim.tbl_extend("force", { path = tokens }, opts or {})
    return self
  end

  function builder:build()
    return register(name, spec)
  end

  return builder
end

--- Create a verb. With a `spec` it registers immediately and returns a handle;
--- without one it returns a fluent builder (call `:build()` to register).
---@param name string
---@param spec? Lib.UserCmd.Composer.Spec
---@return Lib.UserCmd.Composer.Handle|table
function M.verb(name, spec)
  if spec ~= nil then
    return register(name, spec)
  end
  return make_builder(name)
end

--- Write docs for EVERY verb registered in this process.
---@param path? string
---@return boolean ok, string|nil err
function M.document(path)
  local entries = {}
  for _, handle in ipairs(registry.all()) do
    entries[#entries + 1] = {
      name = handle:name(),
      spec = handle:spec(),
      root = tree.build(handle:spec().routes or {}, handle:spec().families),
    }
  end
  if #entries == 0 then
    return false, "composer.document: no verbs registered"
  end
  return docgen.write(entries, path or registry.docs.path, registry.docs.mode)
end

--- Configure docs defaults (output path + write mode) and the help float. A
--- section that is left out stays as it is; a `docs` table replaces the docs
--- options, so `docs = {}` brings the built-in ones back.
---@param opts? Lib.UserCmd.Composer.SetupOpts
function M.setup(opts)
  opts = opts or {}
  if opts.did_you_mean ~= nil then
    did_you_mean.enabled = opts.did_you_mean and true or false
  end
  if opts.docs ~= nil then
    registry.configure(opts.docs)
  end
  if opts.help ~= nil then
    require("lib.nvim.bindings.usercmd.composer.help").setup(opts.help)
  end
end

--- The option float: cheatsheet key in the command line and a replacement for
--- the usage notification. Opt-in -- see `composer.help`.
---@type Lib.UserCmd.Composer.Help
M.help = setmetatable({}, {
  __index = function(_, k)
    return require("lib.nvim.bindings.usercmd.composer.help")[k]
  end,
})

--- Register a custom argument type (validation + completion).
---@param name string
---@param def Lib.UserCmd.Composer.TypeDef
function M.register_type(name, def)
  argtypes.register(name, def)
end

--- The name→handle registry (a copy).
---@return table<string, Lib.UserCmd.Composer.Handle>
function M.registry()
  return registry.map()
end

--- Pre-flight check for EVERY verb registered in this process, keyed by name.
---@return table<string, Lib.UserCmd.Composer.CheckResult[]>
function M.check_all()
  return require("lib.nvim.bindings.usercmd.composer.check").all()
end

--- Routes that may lose data by dropping words silently: they take `!` or say delete/remove/save/rename
--- and are neither `greedy` nor `strict`. A hint, not a failure.
---@return { verb: string, path: string[], hint: string }[]
function M.hints()
  return require("lib.nvim.bindings.usercmd.composer.check").hints()
end

--- Report one verb's route checks through `vim.health`. Call this from your
--- plugin's own `health.lua` — composer cannot register a discoverable
--- `:checkhealth` target on your behalf (Neovim finds those by scanning the
--- runtimepath for a real `lua/<plugin>/health.lua`).
---@param name_or_handle string|Lib.UserCmd.Composer.Handle
function M.checkhealth(name_or_handle)
  return require("lib.nvim.bindings.usercmd.composer.check").checkhealth(name_or_handle)
end

--- Notification-based alternative to `checkhealth`, for plugins with no
--- health.lua to hook into.
---@return boolean ok_overall
function M.notify_check_all()
  return require("lib.nvim.bindings.usercmd.composer.check").notify_check_all()
end

---@type Lib.UserCmd.Composer
return M
