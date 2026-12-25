---@module 'lib.nvim.ui.kit.after_close'
--- Run what was picked in a kit list once the list is closed and Neovim has reported the way back into the window
--- under it. Shared by `kit.menu` and `kit.select`; not part of the public API.
---
--- That report is a `CursorMoved`, it comes with every pick, and it comes on the next pass of the main loop. A window
--- the action opened before it (a hover, a diagnostic, a definition) would take it for a movement and close at once.
--- `vim.schedule` does not help everywhere: a menu delivers its pick from a timer, and what is scheduled there runs
--- before the report.
---
--- So the action is put in FRONT of the typeahead. Neovim reports before it reads the next key, and what was typed
--- after the pick still comes after the action. The keys count as mapped: they are not recorded in a macro.

local modal = require("lib.nvim.ui.kit.modal")

local M = {}

--- How long an action waits for its place in the typeahead before a timer runs it instead.
local FALLBACK_MS = 50

--- How much of an entry's name the warning about a dropped pick shows: the message must fit in one line, a longer one
--- would ask for <CR>.
local LABEL_CELLS = 30

---@class Lib.UI.Kit.AfterClose.Drop
---@field label string  # the name of what was picked, for the warning
---@field warn fun(msg: string)

---@class Lib.UI.Kit.AfterClose.Waiting
---@field id integer
---@field win integer
---@field buf integer
---@field action fun()
---@field release fun()
---@field drop? Lib.UI.Kit.AfterClose.Drop

--- The actions that have not run yet, oldest first. Each is taken out before it runs, so that the call in the
--- typeahead and the timer never both run it.
---@type Lib.UI.Kit.AfterClose.Waiting[]
local waiting = {}
local last_id = 0

--- Say that a pick was dropped: the list is gone and nothing else shows that the pick had no effect.
---@param drop Lib.UI.Kit.AfterClose.Drop
local function warn_dropped(drop)
  local label = drop.label
  if vim.fn.strdisplaywidth(label) > LABEL_CELLS then
    label = vim.fn.strcharpart(label, 0, LABEL_CELLS - 1) .. "…"
  end
  drop.warn(("not run, the focus changed: %s"):format(label ~= "" and label or "menu entry"))
end

---@internal
--- Run the waiting actions up to `id`, oldest first: a second pick puts its call in FRONT of the one of the first.
--- Does nothing when they have run already. When something else took the focus in the meantime, one that has `drop` is
--- dropped with a warning, any other runs all the same.
---@param id integer
---@return nil
function M._run_waiting(id)
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  while waiting[1] and waiting[1].id <= id do
    local w = table.remove(waiting, 1)
    -- Before the action: whoever waits for a free moment looks again on the next tick, after it.
    w.release()
    if w.drop and (w.win ~= win or w.buf ~= buf) then
      warn_dropped(w.drop)
    else
      w.action()
    end
  end
end

--- Whether something typed is half done and would take the next key as its own: a command line, a key that waits for
--- its character, an operator, a register named for the next command.
---@return boolean
local function mid_command()
  local mode = vim.api.nvim_get_mode()
  if mode.blocking or mode.mode:match("^no") or not mode.mode:match("^[nvVsSi\22\19]") then
    return true
  end
  local register, default = vim.v.register, vim.o.clipboard
  return register ~= '"'
    and not (register == "+" and default:find("unnamedplus", 1, true))
    and not (register == "*" and default:find("unnamed", 1, true))
end

--- Run `action` once, after the report. Call it when the list is closed. With half a command typed it runs at once.
---
--- Until then the kit counts as busy: a question that waits in `kit.ask` would take the focus from the action.
---@param action fun()
---@param drop? Lib.UI.Kit.AfterClose.Drop  # drop the action when the focus changed; without it, it always runs: for an
---  answer that someone waits for
---@return nil
function M.run(action, drop)
  if mid_command() then
    action()
    return
  end
  last_id = last_id + 1
  local id = last_id
  waiting[#waiting + 1] = {
    id = id,
    win = vim.api.nvim_get_current_win(),
    buf = vim.api.nvim_get_current_buf(),
    action = action,
    drop = drop,
    release = modal.hold(),
  }
  local call = "<Cmd>lua require('lib.nvim.ui.kit.after_close')._run_waiting(%d)<CR>"
  vim.api.nvim_feedkeys(vim.keycode(call:format(id)), "in", false)
  -- The typeahead can be emptied (an error in someone's autocmd does), and without a user there is no main loop.
  vim.defer_fn(function()
    M._run_waiting(id)
  end, FALLBACK_MS)
end

return M
