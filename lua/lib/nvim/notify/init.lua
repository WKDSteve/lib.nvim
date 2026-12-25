---@module 'lib.nvim.notify'
---@description Generic notification factory for Neovim configs
---
--- Allows per-module prefix configuration while mirroring vim.notify semantics.
--- Also provides safe notification methods for fast event contexts.
---
--- Usage:
---   local notify = require("lib.nvim.notify").create("[my-plugin]")
---   notify.info("Operation completed")
---
--- Safe usage (from fast events):
---   local safe = require("lib.nvim.notify").safe
---   safe.schedule("Message from fast context", vim.log.levels.INFO)

require("lib.nvim.notify.@types")

local min_level = require("lib.nvim.notify.internal.min_level")

local M = {}

-- Global default for the `popup` option of `create()`, set via `M.setup`.
-- Read at *call* time inside `notifier.notify` (not at `create()` time): a
-- notifier is typically built once at module load
-- (`local notify = require("lib.nvim.notify").create(...)`), and resolving
-- the default there would freeze it to whatever was configured before that
-- module happened to load -- the same load-time-binding trap `popup.lua`'s
-- own docs warn about, one layer up.
local default_popup = false

--- Changes module-wide defaults.
---@param opts? Lib.Notify.SetupOpts `popup = true` makes `create()` default to
---popup delivery for notifiers that don't set `popup` explicitly themselves.
---`min_level` hides messages below a level, per source (see the README); it
---replaces the earlier table, and errors are always shown
---@return nil
function M.setup(opts)
  opts = opts or {}
  if opts.popup ~= nil then
    default_popup = opts.popup and true or false
  end
  if opts.min_level ~= nil then
    min_level.set(opts.min_level)
  end
end

--- Create a prefixed notify helper (standard mode, not scheduled)
---@param prefix string Notification prefix, e.g. "[neotree-fs-refactor]"
---@param create_opts? Lib.Notify.CreateOpts `popup = true`/`false` shows messages as a corner toast with history (see lib.nvim.notify.popup) instead of `vim.notify`; omitted, it follows the global default set via `M.setup({ popup = ... })` (default: false)
---@return Lib.Notify.Notifier
function M.create(prefix, create_opts)
  local popup_opt = create_opts and create_opts.popup
  local source = create_opts and create_opts.source
  local messages = create_opts and create_opts.messages

  -- Normalize prefix once
  if type(prefix) ~= "string" then
    prefix = ""
  end

  if prefix ~= "" and not prefix:match("%s$") then
    prefix = prefix .. " "
  end

  -- Deliberately not `---@type Lib.Notify.Notifier`: the table is filled
  -- below, so declaring the class on the empty literal is a `missing-fields`.
  -- The `@return` above is what checks the finished table.
  local notifier = {}

  min_level.note(min_level.name(source, prefix))

  ---Core notify function
  ---@param msg string
  ---@param level? integer
  ---@param opts? table
  function notifier.notify(msg, level, opts)
    if type(msg) ~= "string" then
      msg = tostring(msg)
    end

    level = level or vim.log.levels.INFO
    opts = opts or {}

    local popup = popup_opt
    if popup == nil then
      popup = default_popup
    end
    if popup then
      require("lib.nvim.notify.popup").deliver(prefix .. msg, level, {
        source = source,
        -- The exact text just baked into `msg` above, for `derive_title`'s
        -- title/body split to recognize precisely (not guess from `source`,
        -- which is a separate, often differently-spelled option -- e.g.
        -- `create("[gitsuite]", { source = "gitsuite" })` -- and comparing
        -- against it heuristically both missed real duplicates spelled
        -- differently and, worse, stripped a legitimate `source` prefix
        -- from a message that merely happened to start with similar words
        -- but was never actually prefixed by this factory at all).
        baked_prefix = prefix ~= "" and prefix or nil,
        messages = messages,
        timeout = opts.timeout,
        title = opts.title,
        hl = opts.hl,
      })
      return
    end

    if min_level.active() then
      local name = min_level.name(source, prefix, msg)
      min_level.note_covered(name)
      if min_level.suppressed(name, level) then
        require("lib.nvim.notify.popup").record(prefix .. msg, level, name)
        return
      end
    end

    vim.notify(prefix .. msg, level, opts)
  end

  ---@param msg string
  ---@param opts? table
  function notifier.info(msg, opts)
    notifier.notify(msg, vim.log.levels.INFO, opts)
  end

  --- INFO-level (so `toast_min_level`/history/`:messages` semantics stay the
  --- same as `.info`), but rendered with a distinct "success" highlight --
  --- `vim.log.levels` has no SUCCESS value of its own, so this only changes
  --- the popup toast's color (`opts.hl`, default "DiagnosticOk"), not the
  --- level. A caller can override the color via `opts.hl`.
  ---@param msg string
  ---@param opts? table
  function notifier.success(msg, opts)
    opts = opts or {}
    if opts.hl == nil then
      opts = vim.tbl_extend("force", opts, { hl = "DiagnosticOk" })
    end
    notifier.notify(msg, vim.log.levels.INFO, opts)
  end

  ---@param msg string
  ---@param opts? table
  function notifier.warn(msg, opts)
    notifier.notify(msg, vim.log.levels.WARN, opts)
  end

  ---@param msg string
  ---@param opts? table
  function notifier.error(msg, opts)
    notifier.notify(msg, vim.log.levels.ERROR, opts)
  end

  ---@param msg string
  ---@param opts? table
  function notifier.debug(msg, opts)
    notifier.notify(msg, vim.log.levels.DEBUG, opts)
  end

  local reported = {}

  --- Send `msg` at most once per `key` for this notifier (the counterpart of
  --- `lib.nvim.logger`'s `once`). The key counts as reported also when
  --- `min_level` hides the message.
  ---@param key any Not `nil`.
  ---@param msg string
  ---@param level? Lib.Notify.LogLevel A `vim.log.levels` value or a level name; default INFO.
  ---@param opts? table
  ---@return boolean sent `false` when the key was reported before.
  function notifier.once(key, msg, level, opts)
    if key == nil then
      error("lib.nvim.notify: `once` needs a key", 2)
    end
    if reported[key] then
      return false
    end
    reported[key] = true
    notifier.notify(msg, M.resolve_log_level(level, vim.log.levels.INFO), opts)
    return true
  end

  return notifier
end

-- Export safe notification utilities
M.safe = require("lib.nvim.notify.safe")

-- Export popup delivery (toast + history)
M.popup = require("lib.nvim.notify.popup")

-- Export log-level resolution (also usable standalone at its leaf path,
-- e.g. from lib.nvim.logger)
M.resolve_log_level = require("lib.nvim.notify.resolve_log_level")

---@type Lib.Notify
return M
