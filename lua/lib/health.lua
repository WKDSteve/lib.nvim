---@module 'lib.health'
--- Health check for lib.nvim. Run with `:checkhealth lib`.

local M = {}

-- vim.health shim (start/ok/warn/error/info exist on all supported versions).
local H = vim.health or {}
local h_start = H.start or H.report_start
local h_ok = H.ok or H.report_ok
local h_warn = H.warn or H.report_warn
local h_error = H.error or H.report_error
local h_info = H.info or H.report_info

local MIN_NVIM = { 0, 11, 0 }

local version_ok = require("lib.nvim.health").version_ok

---@type string[] Representative modules spanning both namespaces; each must load.
local PROBE = {
  "lib.lua.tables.array",
  "lib.lua.strings",
  "lib.lua.functions.meta",
  "lib.nvim.notify",
  "lib.nvim.logger",
  "lib.nvim.progress",
  "lib.nvim.ui.kit",
  "lib.nvim.bindings.keymap",
  "lib.nvim.fs.is_dir",
  "lib.nvim.store.project",
  "lib.nvim.frecency",
  "lib.nvim.core",
  "lib.nvim.bindings.usercmd.composer",
  "lib.nvim.bindings.autocmd.dispatcher",
}

---The plugins a lib.nvim module uses when they are there: main module, the name its plugin manager
---lists it under, and what it is for. None is required.
---@type { [1]: string, [2]: string, [3]: string }[]
local OPTIONAL = {
  {
    "fidget",
    "fidget.nvim",
    'progress style "fidget" (lib.nvim.progress); vim.notify without it',
  },
  { "images", "images.nvim", "image preview (lib.nvim.image_preview), first choice" },
  { "snacks", "snacks.nvim", "image preview (lib.nvim.image_preview), second choice" },
  { "image", "image.nvim", "image preview (lib.nvim.image_preview), third choice" },
  {
    "docmap",
    "docmap.nvim",
    "module usage table (lib.nvim.dev.pattern_usage); without it a docmap.nvim checkout is needed beside lib.nvim",
  },
  {
    "runtime-analysis",
    "runtime-analysis.nvim",
    'usage counts of require("lib") (lib.strategies.telemetry_wrap)',
  },
  { "mason-registry", "mason.nvim", "installing project tools (lib.nvim.deps.project)" },
  {
    "pickers",
    "pickers.nvim",
    "the field filter of lib.nvim.logview (pickers.refine); a plain text filter without it",
  },
  { "neo-tree", "neo-tree.nvim", "path under the cursor and reload (lib.nvim.explorer)" },
  { "nvim-tree", "nvim-tree.lua", "path under the cursor and reload (lib.nvim.explorer)" },
  { "oil", "oil.nvim", "path under the cursor and reload (lib.nvim.explorer)" },
  { "noice", "noice.nvim", "message log while noice runs (lib.nvim.messages)" },
  {
    "nvim-treesitter",
    "nvim-treesitter",
    "installing a missing parser (lib.nvim.treesitter.parser_policy)",
  },
  {
    "nvim-web-devicons",
    "nvim-web-devicons",
    "file icons (lib.nvim.ui.icons); the built-in table without it",
  },
  {
    "data",
    "data.nvim",
    "the `json` filter field of lib.nvim.logview; format detection and XML rendering (lib.lua.logview) use built-ins without it",
  },
}

---Optional plugins: one line each. A missing one is information, never a warning, and none is
---loaded for the question (`lib.nvim.require.installed`): a report must not start plugins.
function M.check_optional()
  h_start("lib.nvim: optional plugins")
  local ok_req, req = pcall(require, "lib.nvim.require")
  if not ok_req then
    h_error("lib.nvim.require failed to load: " .. tostring(req))
    return
  end
  for _, dep in ipairs(OPTIONAL) do
    local mod, repo, use = dep[1], dep[2], dep[3]
    if req.installed(mod, { repo = repo }) then
      h_ok(("%s found: %s"):format(repo, use))
    else
      h_info(("%s not installed (optional): %s"):format(repo, use))
    end
  end
end

---Named roots (`lib.nvim.fs.roots`): a root that is unset or points at nothing makes every
---`$NAME/...` path of every plugin that uses the registry fail the same quiet way.
function M.check_roots()
  h_start("lib.nvim: named roots")
  local ok_roots, roots = pcall(require, "lib.nvim.fs.roots")
  if not ok_roots then
    h_error("lib.nvim.fs.roots failed to load: " .. tostring(roots))
    return
  end

  for _, st in ipairs(roots.status()) do
    local p = st.problem
    if p == "unset" then
      if st.kind == "nvim_config" then
        h_warn(("$%s is not available"):format(st.name))
      elseif st.kind == "extra" or st.kind == "registered" then
        h_warn(("$%s (%s root) resolved to nothing"):format(st.name, st.kind))
      else
        h_warn(("$%s is not set"):format(st.name), {
          ("Set the environment variable %s, or define it with"):format(st.name)
            .. ' require("lib.nvim.fs.roots").setup({ extra = { '
            .. st.name
            .. ' = "..." } })',
          "Inside a testing.nvim child the variable also has to be listed in `env_allow`.",
        })
      end
    elseif p == "unresolved_var" then
      h_warn(
        ("$%s: %s starts with `%s`, which has no value"):format(
          st.name,
          tostring(st.raw),
          tostring(st.detail)
        )
      )
    elseif p == "error" then
      h_warn(("$%s: its function raised: %s"):format(st.name, tostring(st.detail)))
    elseif p == "bad_type" then
      h_warn(
        ("$%s: the value is a %s, expected a path or a function returning one"):format(
          st.name,
          tostring(st.detail)
        )
      )
    elseif p == "invalid_name" then
      h_warn(
        ("root name %q is ignored"):format(st.name),
        { "A root name must be letters, digits and underscores, not starting with a digit." }
      )
    elseif p == "not_absolute" then
      h_warn(("$%s is not an absolute path: %s"):format(st.name, tostring(st.raw)))
    elseif p == "too_broad" then
      h_warn(
        ("$%s is the filesystem root or a whole drive (%s): refused as a root"):format(
          st.name,
          tostring(st.raw)
        )
      )
    elseif p == "invalid_path" then
      h_warn(("$%s contains a NUL byte and is ignored"):format(st.name))
    elseif p == "missing_dir" then
      h_warn(("$%s points at a directory that does not exist: %s"):format(st.name, st.root))
    else
      h_ok(("$%s = %s"):format(st.name, st.root))
    end
    if st.env then
      h_warn(
        ("$%s in the environment is %s, but stdpath('config') is %s"):format(
          st.name,
          st.env,
          tostring(st.root)
        ),
        {
          "lib.nvim uses stdpath('config'); `vim.fn.expand('$"
            .. st.name
            .. "')` uses the environment.",
          "Usually a value inherited from a parent Neovim with another NVIM_APPNAME.",
        }
      )
    end
  end
  if not roots.enabled() then
    h_info("fold/remap are disabled (roots.setup({ enable = false }))")
  end
end

---Which backend answers `lib.nvim.ui.dialog` (the one every plugin's yes/no, choice and text prompt
---goes through): ui.nvim's `ui.kit`, the copy that ships here, or the native fallback.
function M.check_dialog()
  h_start("lib.nvim: dialogs")
  local ok_dialog, dialog = pcall(require, "lib.nvim.ui.dialog")
  if not ok_dialog then
    h_error("lib.nvim.ui.dialog failed to load: " .. tostring(dialog))
    return
  end
  -- A kit that is installed but raises when required is not an absent kit: say what it raised.
  local errors = dialog.load_errors()
  local names = vim.tbl_keys(errors)
  table.sort(names)
  for _, name in ipairs(names) do
    h_warn(("%s is installed but failed to load: %s"):format(name, errors[name]))
  end
  -- The kit is chosen per function, so each is reported: an older ui.nvim may lack one of them.
  local native = {}
  for _, fn in ipairs({ "confirm", "ask", "input" }) do
    local backend = dialog.backend(fn)
    if backend == "ui.kit" then
      h_ok(("%s: asked through ui.nvim's ui.kit (your preset applies)"):format(fn))
    elseif backend == "lib.nvim.ui.kit" then
      h_info(
        ("%s: asked through the kit copy in lib.nvim (the default theme); "):format(fn)
          .. "install or update ui.nvim to use your own preset"
      )
    else
      native[#native + 1] = fn
    end
  end
  if #native > 0 then
    h_warn(
      ("no kit provides %s: those fall back to vim.ui.select / vim.ui.input"):format(
        table.concat(native, ", ")
      ),
      {
        "Neither ui.kit nor lib.nvim.ui.kit loaded; run :checkhealth lib for the module probe above.",
      }
    )
  end
end

---Minimum levels set with `notify.setup({ min_level = ... })`, the entries that were ignored and
---the names no notifier of this session carries.
function M.check_notify_levels()
  h_start("lib.nvim: notification levels")
  local ok_ml, min_level = pcall(require, "lib.nvim.notify.internal.min_level")
  if not ok_ml then
    h_error("lib.nvim.notify failed to load: " .. tostring(min_level))
    return
  end
  local report = min_level.report()
  for _, entry in ipairs(report.rejected) do
    h_warn("min_level entry ignored: " .. entry, {
      "Use debug, info, warn or error (or the vim.log.levels value), once per name: keys are"
        .. " compared without case. Errors are always shown.",
    })
  end
  local ok_popup, popup = pcall(require, "lib.nvim.notify.popup")
  if ok_popup then
    local hidden = #vim.tbl_filter(function(entry)
      return entry.hidden
    end, popup.history())
    if hidden > 0 then
      h_info(("hidden messages kept for `:Lib notify history`: %d"):format(hidden))
    end
  end
  if #report.levels == 0 then
    h_info("no minimum level set: every message is shown")
    return
  end
  local names = {}
  for name, value in pairs(vim.log.levels) do
    names[value] = name:lower()
  end
  for _, entry in ipairs(report.levels) do
    -- as the plugin spells it, which need not be the spelling of the setting
    local text = ("min_level %q = %s"):format(entry.name, names[entry.level])
    if entry.known then
      h_ok(text)
    else
      h_warn(text .. ": no notifier of this session has that name", {
        "A typo, or a plugin that is not loaded yet. The name is the notifier's `source`,"
          .. ' else its prefix without the brackets ("[gitsuite]" is "gitsuite").',
      })
    end
  end
end

---The commit date of fzf-lua@029a162a (2026-06-28), the oldest state `lib.nvim.pick` is known to work with when a list is
---brought back (`:FzfLua resume`). With one of April 2026 the list ends at once.
local FZF_LUA_SINCE = 1782624013

---The folder of an installed fzf-lua, asked without loading it.
---@return string|nil
local function fzf_lua_dir()
  local cfg = package.loaded["lazy.core.config"]
  local plugin = type(cfg) == "table" and type(cfg.plugins) == "table" and cfg.plugins["fzf-lua"]
  if type(plugin) == "table" and type(plugin.dir) == "string" then
    return vim.fn.isdirectory(plugin.dir) == 1 and plugin.dir or nil
  end
  local file = vim.api.nvim_get_runtime_file("lua/fzf-lua/init.lua", false)[1]
  return file and vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(file)))) or nil
end

---Whether the installed fzf-lua is recognizably too old for `lib.nvim.pick`. Says nothing without fzf-lua.
function M.check_fzf_lua()
  local dir = fzf_lua_dir()
  if not dir then
    return
  end
  h_start("lib.nvim: fzf-lua")
  local time
  -- only a checkout of its own: git would else answer for a repository around the folder
  if (vim.uv or vim.loop).fs_stat(dir .. "/.git") then
    local ok_run, run = pcall(function()
      return require("lib.nvim.git").run(
        { "log", "-1", "--format=%ct" },
        { dir = dir, read_only = true, timeout_ms = 5000 }
      )
    end)
    time = ok_run and run.ok and tonumber(vim.trim(run.stdout or "")) or nil
  end
  if not time then
    h_info("its version cannot be told (no git checkout)")
  elseif time < FZF_LUA_SINCE then
    h_warn(
      ("its last commit is of %s: a list brought back with `:FzfLua resume` may end at once"):format(
        os.date("!%Y-%m-%d", time)
      ),
      { "Update fzf-lua to commit 029a162a (2026-06-28) or newer." }
    )
  else
    h_ok("recent enough to bring a list back (`:FzfLua resume`)")
  end
end

---Deprecated Neovim calls still in the user's config (`lib.nvim.dev.deprecations`): the
---on-demand counterpart of its `watch()` save hook, which only sees the file just saved.
function M.check_deprecations()
  local ok_dep, dep = pcall(require, "lib.nvim.dev.deprecations")
  if not ok_dep then
    h_start("lib.nvim: deprecated API calls")
    h_error("lib.nvim.dev.deprecations failed to load: " .. tostring(dep))
    return
  end
  dep.health({ vim.fn.stdpath("config") })
end

---Runs all lib.nvim health checks and reports via vim.health.
function M.check()
  -- Neovim version --------------------------------------------------------
  h_start("lib.nvim: environment")
  local v = vim.version()
  local vstr = ("%d.%d.%d"):format(v.major, v.minor, v.patch)
  if version_ok(MIN_NVIM) then
    h_ok(("Neovim %s (>= %d.%d.%d)"):format(vstr, MIN_NVIM[1], MIN_NVIM[2], MIN_NVIM[3]))
  else
    h_warn(
      ("Neovim %s is older than the recommended %d.%d.%d"):format(
        vstr,
        MIN_NVIM[1],
        MIN_NVIM[2],
        MIN_NVIM[3]
      ),
      { "Some lib.nvim modules need the single-value vim.validate form and will fail." }
    )
  end
  if vim.uv or vim.loop then
    h_ok("libuv bridge available (vim.uv)")
  else
    h_error("vim.uv / vim.loop missing", { "Upgrade to a Neovim build with libuv support" })
  end

  -- Configuration ---------------------------------------------------------
  h_start("lib.nvim: configuration")
  local ok_cfg, cfg = pcall(require, "lib.config")
  if ok_cfg then
    local strat = cfg.get().strategy
    h_ok(("aggregator strategy: %q"):format(strat))
    h_info(('require("lib") -> %s'):format(cfg.strategy_module()))
  else
    h_error("lib.config failed to load: " .. tostring(cfg))
  end

  -- Module resolution -----------------------------------------------------
  h_start("lib.nvim: module resolution")
  local failed = 0
  for _, mod in ipairs(PROBE) do
    local ok, err = pcall(require, mod)
    if ok then
      h_ok(mod)
    else
      failed = failed + 1
      h_error(mod .. " failed to load", { tostring(err):gsub("\n.*", "") })
    end
  end
  if failed == 0 then
    h_ok(("all %d probed modules load"):format(#PROBE))
  end

  -- Aggregator surface ----------------------------------------------------
  h_start("lib.nvim: aggregator")
  local ok_lib, lib = pcall(require, "lib")
  if ok_lib then
    local ok_access = pcall(function()
      return lib.notify and lib.map and lib.is_windows
    end)
    if ok_access then
      h_ok('require("lib") resolves keys (notify, map, is_windows, …)')
    else
      h_warn('require("lib") loaded but key access failed')
    end
  else
    h_error('require("lib") failed: ' .. tostring(lib))
  end

  M.check_roots()

  -- Active loggers --------------------------------------------------------
  -- Reports what each plugin registered via lib.nvim.logger.new(), so a bug
  -- report can name the log file to attach without the user having to know
  -- where it lives.
  h_start("lib.nvim: loggers")
  local ok_logger, logger = pcall(require, "lib.nvim.logger")
  if not ok_logger then
    h_error("lib.nvim.logger failed to load: " .. tostring(logger))
  elseif not logger.is_enabled() then
    h_info("logging is globally disabled (logger.set_enabled(false))")
  else
    local loggers = logger.loggers()
    if #loggers == 0 then
      h_info("no loggers created yet (a plugin creates one on its first setup)")
    else
      for _, inst in ipairs(loggers) do
        h_info(
          ("%s — level %d, file: %s"):format(
            tostring(inst.name),
            tonumber(inst.level) or -1,
            inst.file or "disabled"
          )
        )
      end
    end
  end

  M.check_dialog()
  M.check_notify_levels()
  M.check_optional()
  M.check_fzf_lua()
  M.check_deprecations()
end

return M
