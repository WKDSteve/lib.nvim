---@module 'lib.nvim.pick.engines'
---The engine a caller of `lib.nvim.pick` names (`engine` of `list` and `select`): who answers for it, and why nobody
---does. `lib.nvim.pick` calls it only when there is an `engine`.
---
---A provider with a `serves` function is asked first and gets one name at a time (pickers.nvim answers with its own
---adapters). What it does not know is answered here: `kit`, `ui_select`, and telescope, fzf-lua and snacks through
---the small adapters beside this file.
---
---Rules: another engine than a named one never answers. Not served means that nothing opened, no callback runs and the
---reason comes back. Of an order the first engine that is there answers; one that is there and fails ends the search.

local closing = require("lib.nvim.pick.engines.closing")
local fallback = require("lib.nvim.pick.fallback")

local M = {}

---@type table<string, { plugin: string, adapter: string, modules: string[] }>
local OWN = {
  telescope = {
    plugin = "telescope.nvim",
    adapter = "lib.nvim.pick.engines.telescope",
    modules = {
      "telescope.pickers",
      "telescope.finders",
      "telescope.config",
      "telescope.actions",
      "telescope.actions.state",
    },
  },
  ["fzf-lua"] = {
    plugin = "fzf-lua",
    adapter = "lib.nvim.pick.engines.fzf_lua",
    modules = { "fzf-lua", "fzf-lua.config" },
  },
  snacks = {
    plugin = "snacks.nvim",
    adapter = "lib.nvim.pick.engines.snacks",
    modules = { "snacks", "snacks.picker" },
  },
}

---@param err any
---@return string
local function first_line(err)
  return (tostring(err):match("^[^\r\n]*"))
end

---The program fzf-lua would start: its `fzf_bin`, else `fzf`, else the one of the Vim plugin fzf.
---@return boolean
local function has_fzf()
  local globals = require("fzf-lua.config").globals
  local bin = type(globals) == "table" and globals.fzf_bin or nil
  if type(bin) == "string" and vim.fn.executable(vim.fn.expand(bin)) == 1 then
    return true
  end
  return vim.fn.executable("fzf") == 1 or (pcall(vim.fn["fzf#exec"]))
end

---Why telescope, fzf-lua or snacks cannot be used here, nil when it can. For a provider that serves them, too.
---@param name string
---@return string|nil reason
function M.missing(name)
  local own = OWN[name]
  if not own then
    return "unknown engine"
  end
  for _, module in ipairs(own.modules) do
    local ok, err = pcall(require, module)
    if not ok then
      if tostring(err):find(("module '%s' not found"):format(module), 1, true) then
        return own.plugin .. " is not installed"
      end
      return ("%s does not load (%s)"):format(own.plugin, first_line(err))
    end
  end
  if name == "fzf-lua" and not has_fzf() then
    return "the program fzf is not installed"
  end
  return nil
end

---What of a list the adapters here do not have; pickers.nvim does.
---@param opts Lib.Pick.ListOpts
---@return string|nil reason
local function beyond(opts)
  local what
  if opts.preview then
    what = "a preview"
  elseif type(opts.items) == "function" then
    what = "items from a producer"
  elseif opts.selectable then
    what = "rows that cannot be chosen"
  elseif opts.marked_keys then
    what = "rows marked from the start"
  end
  for _, action in pairs(opts.actions or {}) do
    if type(action) == "table" and action.key and action.fn then
      if action.close == false then
        what = "an action that keeps the list open"
      elseif not action.key:match("^<[^<>]+>$") then
        return ("%s is no key for a list that is typed in"):format(action.key)
      end
    end
  end
  return what and (what .. " needs pickers.nvim") or nil
end

---@param provider Lib.Pick.Provider|nil
---@param name string
---@param op string
---@return boolean|nil yes  nil: the provider does not know this engine
---@return string|nil reason
local function ask(provider, name, op)
  if not provider or type(provider.serves) ~= "function" or type(provider[op]) ~= "function" then
    return nil, nil
  end
  local ok, yes, why = pcall(provider.serves, name, op)
  if not ok then
    return false, first_line(yes)
  end
  return yes, why
end

---Who answers `op` for the engine `name`.
---@param name string
---@param op "list"|"select"
---@param provider Lib.Pick.Provider|nil
---@param opts Lib.Pick.ListOpts|nil  a list that is to be opened
---@return "provider"|"kit"|"ui_select"|"own"|nil who
---@return string|nil reason
local function route(name, op, provider, opts)
  local yes, why = ask(provider, name, op)
  if yes then
    return "provider", nil
  elseif yes == false then
    return nil, why or "not served"
  end
  if name == "kit" then
    return "kit", nil
  elseif name == "ui_select" then
    if op == "select" then
      return "ui_select", nil
    end
    return nil, "vim.ui.select has no list with a handle"
  elseif name == "native" then
    return nil, "only a pickers.nvim that is set up and serves engines by name has it"
  end
  local reason = M.missing(name) or (opts and beyond(opts))
  if reason then
    return nil, reason
  end
  return "own", nil
end

---@param engine any
---@return string[]|nil names
local function names_of(engine)
  if type(engine) == "string" then
    return { engine }
  end
  if type(engine) ~= "table" or #engine == 0 then
    return nil
  end
  for _, name in ipairs(engine) do
    if type(name) ~= "string" then
      return nil
    end
  end
  return engine
end

---Whether `engine` (a name or an order) answers `op`, and if not, why.
---@param engine string|string[]
---@param op "list"|"select"
---@param provider Lib.Pick.Provider|nil
---@return boolean
---@return string|nil reason
function M.serves(engine, op, provider)
  if op ~= "list" and op ~= "select" then
    return false, ("only list and select take an engine, not %s"):format(tostring(op))
  end
  local reasons = {}
  for _, name in ipairs(names_of(engine) or {}) do
    local who, why = route(name, op, provider)
    if who then
      return true, nil
    end
    reasons[#reasons + 1] = name .. ": " .. why
  end
  return false, #reasons > 0 and table.concat(reasons, "; ") or "no engine is named"
end

---Take away what an engine that failed has left on the screen. Telescope has typed an `A` ahead by then, which would
---start Insert mode in the user's own window: what is typed after it leaves it again and puts the cursor back.
---@param before table<integer, true>
---@param win integer
---@param mode string
---@param view table
local function tidy(before, win, mode, view)
  local left = vim.tbl_filter(function(w)
    return not before[w]
  end, vim.api.nvim_list_wins())
  for _, w in ipairs(left) do
    pcall(vim.api.nvim_win_close, w, true)
  end
  if #left == 0 or not vim.api.nvim_win_is_valid(win) then
    return
  end
  pcall(vim.api.nvim_set_current_win, win)
  if mode:sub(1, 1) ~= "i" then
    local back = ("<C-\\><C-n><Cmd>call winrestview(%s)<CR>"):format(vim.fn.string(view))
    vim.api.nvim_feedkeys(vim.keycode(back), "n", false)
  end
end

---Call `fn`, which opens a list. When it raises or opens nothing, no window of it stays.
---@param mode string  The mode the user was in before the list, to go back to.
---@param fn fun(...): any, string|nil
---@return boolean ok
---@return any opened  The error of a call that raised.
---@return string|nil reason
function M.attempt(mode, fn, ...)
  local win = vim.api.nvim_get_current_win()
  local before, view = {}, vim.fn.winsaveview()
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    before[w] = true
  end
  local ok, opened, reason = pcall(fn, ...)
  if not ok or not opened then
    tidy(before, win, mode, view)
  end
  return ok, opened, reason
end

---Open with the first of the named engines that is there.
---@param engine string|string[]
---@param op "list"|"select"
---@param provider Lib.Pick.Provider|nil
---@param opts Lib.Pick.ListOpts|nil
---@param open fun(who: string, name: string, guard: fun(fn: function|nil): function): any, string|nil  A falsy first value: did not open, and why. `guard` wraps the callbacks: they wait until it is known that the list is open, and are dead when it did not open.
---@return any opened
---@return string|nil reason
function M.open(engine, op, provider, opts, open)
  local reasons, mode = {}, vim.api.nvim_get_mode().mode
  for _, name in ipairs(names_of(engine) or {}) do
    local who, why = route(name, op, provider, opts)
    if who then
      local state, early = "opening", nil
      local function guard(fn)
        return function(...)
          if state == "opening" then
            -- before the call has returned nobody knows whether it opened
            early = early or vim.F.pack_len(fn or function() end, ...)
          elseif state == "open" and fn then
            fn(...)
          end
        end
      end
      local ok, opened, reason = M.attempt(mode, open, who, name, guard)
      if ok and opened then
        state = "open"
        if early then
          early[1](unpack(early, 2, early.n))
        end
        return opened, nil
      end
      state = "over"
      if not ok then
        reasons[#reasons + 1] = ("%s: failed to open (%s)"):format(name, first_line(opened))
        break
      end
      why = reason or "did not open"
    end
    reasons[#reasons + 1] = name .. ": " .. why
  end
  return nil, #reasons > 0 and table.concat(reasons, "; ") or "no engine is named"
end

---@param text any
---@return string
local function flat(text)
  return (tostring(text):gsub("[\r\n\t]+", " "))
end

---What a row shows and what the typed words are matched against.
---@param item any
---@param opts Lib.Pick.ListOpts
---@return string shown
---@return string ordinal
local function texts(item, opts)
  local text = opts.text and flat(opts.text(item)) or nil
  if not opts.format then
    text = text or flat(item)
    return text, text
  end
  local chunks = opts.format(item)
  if type(chunks) == "table" then
    local parts = {}
    for i, chunk in ipairs(chunks) do
      parts[i] = tostring(chunk[1] or "")
    end
    chunks = table.concat(parts)
  end
  local shown = flat(chunks)
  return shown, text or shown
end

---The `list` of the adapter of `name`, in the terms of a provider.
---@param name string
---@return fun(opts: Lib.Pick.ListOpts): Lib.Pick.Handle
function M.own_list(name)
  return function(opts)
    local items = opts.items --[[@as any[] ]]
    -- one showing of the list, with its one end
    ---@class Lib.Pick.OwnRound
    ---@field over? boolean
    ---@field told? boolean  over by an answer or a dismissal, not by the caller
    ---@field dismissed? boolean  over, and `on_cancel` is still to be told
    ---@field gone? boolean  the engine has closed it; whether that was a dismissal shows in the next step
    ---@field why? string  why it was not followed by another one when the engine brought the list back
    ---@field on_select? function
    ---@field on_cancel? function
    local round = { on_select = opts.on_select, on_cancel = opts.on_cancel } ---@type Lib.Pick.OwnRound
    ---@type Lib.Pick.EngineCall
    local call = {
      title = opts.title or "Pick",
      query = opts.query,
      marks = opts.marks ~= false,
      rows = {},
      keys = {},
    }
    for i, item in ipairs(items) do
      local shown, ordinal = texts(item, opts)
      call.rows[i] = { index = i, shown = shown, ordinal = ordinal }
      if opts.cursor_key ~= nil and not call.cursor then
        local key = item
        if opts.key then
          key = opts.key(item)
        end
        call.cursor = key == opts.cursor_key and i or nil
      end
    end

    ---@param index integer|nil
    ---@param marked integer[]
    ---@return Lib.Pick.Selection
    local function selection(index, marked)
      table.sort(marked)
      local current = index and items[index]
      local picked = vim.tbl_map(function(i)
        return items[i]
      end, call.marks and marked or {})
      return { current = current, marked = picked, items = #picked > 0 and picked or { current } }
    end

    ---Whether what the user does now ends the round. If not, the user is told.
    local function ends()
      if round.over then
        if round.told then
          closing.answered_before(round.why)
        end
        return false
      end
      round.over, round.told = true, true
      return true
    end

    function call.choose(index, marked, run)
      if index == nil or not ends() then
        return
      end
      local on_select = round.on_select
      local sel = selection(index, marked)
      -- once the engine has closed its window and left its mode
      vim.schedule(function()
        closing.after_terminal(function()
          if run then
            run(sel)
          elseif on_select then
            on_select(sel.current, sel)
          end
        end)
      end)
    end

    ---The list ends with something the engine itself has done with a row. `run` comes after `on_cancel`.
    function call.leave(how, run)
      if not ends() then
        return false
      end
      local on_cancel = round.on_cancel
      vim.schedule(function()
        closing.after_terminal(function()
          if on_cancel then
            on_cancel(how)
          end
          if run then
            run()
          end
        end)
      end)
      return true
    end

    function call.closed()
      local mine = round
      if _G.TRACE then
        local from =
          debug.traceback("", 2):gsub("[^\n]*[/\\]fzf%-lua[/\\]lua[/\\]fzf%-lua[/\\]", "")
        local at = from:match("\n([^\n]-:%d+): in function 'close'\n[^\n]-:(%d+)")
          or from:gsub("%s+", " "):sub(1, 300)
        _G.TRACE[#_G.TRACE + 1] = ("%d closed over=%s: %s"):format(
          vim.uv.hrtime() / 1e6,
          tostring(mine.over),
          at
        )
      end
      mine.gone = true
      vim.schedule(function()
        if not mine.over or mine.dismissed then
          mine.over, mine.told, mine.dismissed = true, true, nil
          if mine.on_cancel then
            closing.after_terminal(mine.on_cancel)
          end
        end
      end)
    end

    function call.reopened()
      if _G.TRACE then
        local line = "%d reopened gone=%s over=%s told=%s"
        _G.TRACE[#_G.TRACE + 1] = line:format(
          vim.uv.hrtime() / 1e6,
          tostring(round.gone),
          tostring(round.over),
          tostring(round.told)
        )
      end
      if round.gone and not round.over then
        -- closed and brought back in one step: `closed` tells it in the next one
        round.over, round.told, round.dismissed = true, true, true
      end
      if not round.told or not opts.resumed then
        return
      end
      local callbacks, why = opts.resumed()
      if callbacks then
        round = { on_select = callbacks.on_select, on_cancel = callbacks.on_cancel }
      else
        round.why = why
      end
    end

    if opts.location then
      call.places = require("lib.nvim.pick.engines.place").new(opts.location, function(i)
        return items[i]
      end)
    end

    local action_names = vim.tbl_keys(opts.actions or {})
    table.sort(action_names)
    local over_handle ---@type table
    for _, action_name in ipairs(action_names) do
      local action = opts.actions[action_name]
      call.keys[#call.keys + 1] = {
        key = action.key,
        desc = action.desc or action_name,
        run = function(sel)
          action.fn(sel, over_handle)
        end,
      }
    end

    local view = require(OWN[name].adapter).open(call)
    local function nothing() end
    ---@diagnostic disable-next-line: missing-fields
    local handle = { ---@type Lib.Pick.Handle
      current = function()
        local index = not round.over and view.current and view.current() or nil
        return index and items[index] or nil
      end,
      marked = function()
        return not round.over and view.marked and selection(nil, view.marked()).marked or {}
      end,
      query = view.query,
      close = function()
        if not round.over then
          round.over = true
          view.close()
        end
      end,
      is_closed = function()
        return round.over == true
      end,
    }
    -- what an action gets: the list is closed by then, so there is nothing left to change
    over_handle = setmetatable({
      set_items = nothing,
      append = nothing,
      done = nothing,
      set_title = nothing,
      refresh = nothing,
    }, { __index = handle })
    return handle
  end
end

---`select` on the adapter of `name`.
---@param name string
---@param items any[]
---@param opts Lib.Pick.SelectOpts
---@param on_choice fun(item: any|nil, idx: integer|nil)
local function own_select(name, items, opts, on_choice)
  local rows = {}
  for i = 1, #items do
    rows[i] = i
  end
  return M.own_list(name)({
    title = opts.prompt or "Select",
    items = rows,
    marks = false,
    cursor_key = opts.initial_index,
    text = function(i)
      return (opts.format_item or tostring)(items[i])
    end,
    on_select = function(i)
      on_choice(items[i], i)
    end,
    on_cancel = function()
      on_choice(nil, nil)
    end,
  })
end

---@param opts Lib.Pick.ListOpts
---@param provider Lib.Pick.Provider|nil
---@param with_handle fun(list_fn: function, opts: Lib.Pick.ListOpts): Lib.Pick.Handle|nil, string|nil
---@return Lib.Pick.Handle|nil
---@return string|nil reason
function M.list(opts, provider, with_handle)
  return M.open(opts.engine, "list", provider, opts, function(who, name, guard)
    local o = vim.tbl_extend("force", opts, {
      engine = name,
      on_select = guard(opts.on_select),
      on_cancel = guard(opts.on_cancel),
    })
    if who == "kit" then
      return fallback.list(o)
    end
    return with_handle(who == "provider" and provider.list or M.own_list(name), o)
  end)
end

---@param items any[]
---@param opts Lib.Pick.SelectOpts
---@param on_choice fun(item: any|nil, idx: integer|nil)
---@param provider Lib.Pick.Provider|nil
---@return boolean opened
---@return string|nil reason
function M.select(items, opts, on_choice, provider)
  local opened, reason = M.open(opts.engine, "select", provider, nil, function(who, name, guard)
    local done = guard(on_choice)
    if #items == 0 then
      vim.schedule(function()
        done(nil, nil)
      end)
      return true
    end
    local o = vim.tbl_extend("force", opts, { engine = name })
    if who == "provider" then
      local answer, why = provider.select(items, o, done)
      return answer ~= false, why
    elseif who == "kit" then
      return fallback.select(items, o, done)
    elseif who == "ui_select" then
      vim.ui.select(items, { prompt = o.prompt, format_item = o.format_item }, done)
      return true
    end
    return own_select(name, items, o, done)
  end)
  return opened and true or false, reason
end

return M
