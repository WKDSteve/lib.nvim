---@module 'lib.nvim.treesitter.parser_policy'
--- Prompt-or-auto-install policy for missing-but-available treesitter parsers.
---
--- `lib.nvim.treesitter.guard` decides WHETHER treesitter should activate for
--- a filetype at all (a curated allowlist); this module decides what happens
--- when it should, but the parser for that filetype's language simply isn't
--- installed yet. Three modes, switchable at runtime:
---
---   "off"    — do nothing (today's default behaviour before this module existed)
---   "prompt" — ask once per language via a themed select prompt (default)
---   "auto"   — install immediately, no prompt, just a short notify
---
--- A "Never for <lang>" answer in "prompt" mode is remembered in
--- `stdpath("cache")` via `lib.nvim.cache.disk` (survives restarts) so the
--- same language never re-prompts. `reset_declined()` clears that list.
---
--- This module never calls `vim.treesitter.start()` itself — callers pass
--- `opts.on_installed` to `ensure()` and decide what "the parser just
--- became available" means for their buffer(s).
---
--- Usage:
--- ```lua
--- local policy = require("lib.nvim.treesitter.parser_policy")
--- policy.setup({ mode = "prompt" })
---
--- vim.api.nvim_create_autocmd("FileType", {
---   callback = function(args)
---     local lang = vim.treesitter.language.get_lang(vim.bo[args.buf].filetype)
---     policy.ensure(lang, {
---       on_installed = function()
---         pcall(vim.treesitter.start, args.buf)
---       end,
---     })
---   end,
--- })
--- ```

require("lib.nvim.treesitter.parser_policy.@types")

local notify = require("lib.nvim.notify").create("[lib.nvim.treesitter.parser_policy]")
local disk = require("lib.nvim.cache.disk")

local CACHE_NS = "lib.nvim.treesitter.parser_policy"

---@type table<string, boolean>
local VALID_MODES = { off = true, prompt = true, auto = true }

---@type Lib.Treesitter.ParserPolicy.Mode
local MODE = "prompt"

---@type table<string, boolean> languages currently mid-install or mid-prompt
local PENDING = {}

---@type table<string, boolean> languages the user said "never" to
local DECLINED = {}

--- `kit.select` is backed by a single shared chooser instance (see
--- lib.nvim.ui.kit.chooser: "single active chooser"); opening a second one
--- while a first is still up silently closes the first instead of erroring.
--- Without a queue here, two `FileType` events landing close together (e.g.
--- a background buffer's filetype firing right after the file you actually
--- opened) would race for that one chooser: whichever popup opens second
--- wins the display AND your next keypress, while the first's prompt just
--- vanishes as a silent cancel. Queueing so only one language ever prompts
--- at a time turns that into two sequential, individually-answerable
--- prompts instead.
---@type { lang: string, opts: Lib.Treesitter.ParserPolicy.EnsureOpts }[]
local QUEUE = {}

---@type string|nil lang whose prompt currently owns the shared kit chooser
local PROMPT_LANG = nil

---@internal
--- Load a previously persisted declined-set, if any. Best-effort: a missing
--- or unreadable cache file just leaves DECLINED empty, same as first run.
---@return nil
local function load_declined()
  local data = disk.load(CACHE_NS)
  if type(data) == "table" and type(data.declined) == "table" then
    DECLINED = data.declined
  end
end

load_declined()

---@internal
---@return nil
local function persist_declined()
  -- Another Neovim may have declined a language since this one read the file: keep its answers.
  local data = disk.load(CACHE_NS)
  if type(data) == "table" and type(data.declined) == "table" then
    for lang, no in pairs(data.declined) do
      DECLINED[lang] = no
    end
  end
  local ok, err = disk.save(CACHE_NS, { declined = DECLINED })
  if not ok then
    notify.warn("failed to persist declined parsers: " .. tostring(err))
  end
end

---@internal
---@param lang string
---@return nil
local function decline(lang)
  DECLINED[lang] = true
  persist_declined()
end

local M = {}

---@param opts? Lib.Treesitter.ParserPolicy.SetupOpts
---@return nil
function M.setup(opts)
  opts = opts or {}
  if opts.mode ~= nil then
    local ok, err = M.set_mode(opts.mode)
    if not ok then
      notify.warn(err or ("unsupported parser policy mode: %s"):format(tostring(opts.mode)))
    end
  end
end

---@return Lib.Treesitter.ParserPolicy.Mode
function M.get_mode()
  return MODE
end

---@param mode Lib.Treesitter.ParserPolicy.Mode
---@return boolean ok
---@return string? err
function M.set_mode(mode)
  if not VALID_MODES[mode] then
    return false, ("invalid mode '%s' (expected off|prompt|auto)"):format(tostring(mode))
  end
  MODE = mode
  return true
end

---@return string[]
function M.declined()
  local out = {}
  for lang in pairs(DECLINED) do
    out[#out + 1] = lang
  end
  table.sort(out)
  return out
end

---@return nil
function M.reset_declined()
  DECLINED = {}
  disk.clear(CACHE_NS)
end

---@internal
--- Kick off an actual parser installation via `nvim-treesitter`'s `install`
--- API. No-op (silently) if that API isn't present/shaped as expected.
---@param lang string
---@param on_installed? fun(lang: string)
---@return nil
local function install(lang, on_installed)
  local ok_ts, ts = pcall(require, "nvim-treesitter")
  if not ok_ts or type(ts.install) ~= "function" then
    PENDING[lang] = nil
    return
  end

  PENDING[lang] = true
  notify.info(("installing parser '%s' …"):format(lang))

  local ok_call, task = pcall(ts.install, { lang })
  if not ok_call or type(task) ~= "table" or type(task.await) ~= "function" then
    PENDING[lang] = nil
    notify.warn(("could not start install for '%s'"):format(lang))
    return
  end

  task:await(function(err)
    PENDING[lang] = nil
    if err then
      notify.warn(("installing '%s' failed: %s"):format(lang, tostring(err)))
      return
    end
    notify.info(("parser '%s' installed"):format(lang))
    if type(on_installed) == "function" then
      pcall(on_installed, lang)
    end
  end)
end

---Read-only: where does the parser for `lang` stand right now? No prompt,
---no install, no `vim.treesitter.language.add` -- safe to call from a scan.
---
---  * `"installed"`   a parser library for `lang` is on `runtimepath` (the
---                    bundled ones and everything `nvim-treesitter` installed
---                    are, since its install dir is added there), or
---                    `nvim-treesitter` lists it as installed
---  * `"available"`   not installed, but `nvim-treesitter` can install it
---  * `"unavailable"` not installed and `nvim-treesitter` does not know it
---  * `"unknown"`     `nvim-treesitter` is not loadable and nothing is on
---                    `runtimepath`: cannot tell, and nothing can be installed
---@param lang string
---@return "installed"|"available"|"unavailable"|"unknown" state
function M.status(lang)
  if type(lang) ~= "string" or lang == "" then
    return "unavailable"
  end
  if #vim.api.nvim_get_runtime_file("parser/" .. lang .. ".*", false) > 0 then
    return "installed"
  end
  local ok_ts, ts = pcall(require, "nvim-treesitter")
  if not ok_ts or type(ts.get_installed) ~= "function" or type(ts.get_available) ~= "function" then
    return "unknown"
  end
  if vim.list_contains(ts.get_installed(), lang) then
    return "installed"
  end
  if vim.list_contains(ts.get_available(), lang) then
    return "available"
  end
  return "unavailable"
end

---Install the parser for `lang` NOW, whatever the mode (even `"off"`), and
---never asking: the caller has already asked, in its own UI, and owns that
---confirmation. `ensure()` is the prompting entry point; this is what a
---caller that batched several languages into one question calls afterwards.
---A language that is already installing, or that `nvim-treesitter` cannot
---install, is refused.
---@param lang string
---@param on_installed? fun(lang: string)
---@return boolean started false when nothing was started (and why is in `status`)
function M.install(lang, on_installed)
  if type(lang) ~= "string" or lang == "" or PENDING[lang] then
    return false
  end
  if M.status(lang) ~= "available" then
    return false
  end
  install(lang, on_installed)
  return PENDING[lang] == true
end

---@internal
--- Forward-declared: `process_queue` and `open_prompt` call each other
--- (a resolved prompt processes the queue, which may open the next prompt).
---@type fun(lang: string, opts: Lib.Treesitter.ParserPolicy.EnsureOpts)
local open_prompt

---@internal
--- Pop the next queued language (if any) and prompt for it, once the shared
--- chooser is free again. No-op if a prompt is still active or nothing is
--- queued.
---@return nil
local function process_queue()
  if PROMPT_LANG ~= nil then
    return
  end
  local next_entry = table.remove(QUEUE, 1)
  if next_entry then
    open_prompt(next_entry.lang, next_entry.opts)
  end
end

---@internal
--- Open the install-prompt for `lang`. Assumes the shared kit chooser is
--- free — callers must check/set `PROMPT_LANG` themselves (`ensure()` and
--- `process_queue()` both do). Deferred one tick via `vim.schedule`: this
--- fires from a `FileType` autocmd mid-`:edit`, and whatever opened the
--- buffer (a picker, session restore, …) often does its own focus/cleanup
--- on a scheduled tick right after — opening synchronously here would win
--- focus only to have it stolen back a moment later. Scheduling puts us
--- after that cleanup instead.
---@param lang string
---@param opts Lib.Treesitter.ParserPolicy.EnsureOpts
---@return nil
open_prompt = function(lang, opts)
  PROMPT_LANG = lang
  vim.schedule(function()
    local ok_kit, kit = pcall(require, "lib.nvim.ui.kit")
    if not ok_kit then
      -- No UI toolkit available: fail safe to "do nothing" rather than a raw
      -- vim.ui.select, so this module never assumes a specific picker stack.
      PENDING[lang] = nil
      PROMPT_LANG = nil
      process_queue()
      return
    end

    kit.popup({
      type = "select",
      message = ("Treesitter parser '%s' is not installed. Install now?"):format(lang),
      selection = { "Yes", "No", ("Never for '%s'"):format(lang) },
      respect_override = true,
      on_select = function(choice)
        PENDING[lang] = nil
        PROMPT_LANG = nil
        if choice == "Yes" then
          install(lang, opts.on_installed)
        elseif type(choice) == "string" and choice:match("^Never") then
          decline(lang)
        end
        -- "No": deliberately no state change - ask again next time.
        process_queue()
      end,
      on_cancel = function()
        PENDING[lang] = nil
        PROMPT_LANG = nil
        process_queue()
      end,
    })
  end)
end

---Ensure a treesitter parser is installed for `lang`, following the current
---policy mode. No-op if `lang` is empty, already installed, not a known
---installable parser, already pending, or (in "prompt" mode) declined.
---@param lang string
---@param opts? Lib.Treesitter.ParserPolicy.EnsureOpts
---@return nil
function M.ensure(lang, opts)
  opts = opts or {}
  if MODE == "off" or type(lang) ~= "string" or lang == "" then
    return
  end
  if PENDING[lang] then
    return
  end

  local ok_ts, ts = pcall(require, "nvim-treesitter")
  if not ok_ts or type(ts.get_installed) ~= "function" or type(ts.get_available) ~= "function" then
    return
  end

  for _, installed in ipairs(ts.get_installed()) do
    if installed == lang then
      return
    end
  end

  local available = false
  for _, candidate in ipairs(ts.get_available()) do
    if candidate == lang then
      available = true
      break
    end
  end
  if not available then
    return
  end

  if MODE == "auto" then
    install(lang, opts.on_installed)
    return
  end

  -- MODE == "prompt"
  if DECLINED[lang] then
    return
  end

  PENDING[lang] = true
  if PROMPT_LANG ~= nil then
    -- A different language's prompt already owns the shared kit chooser;
    -- queue instead of opening a second one that would silently clobber it.
    QUEUE[#QUEUE + 1] = { lang = lang, opts = opts }
    return
  end
  open_prompt(lang, opts)
end

---@type Lib.Treesitter.ParserPolicy
return M
