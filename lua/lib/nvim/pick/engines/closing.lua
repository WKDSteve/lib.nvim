---@module 'lib.nvim.pick.engines.closing'
---What the end of a list on a foreign picker does to the window behind it, and how to come after it. For the adapters
---beside this file and for a provider with adapters of its own.

local api = vim.api

local M = {}

---How long a report waits for the end of terminal mode at most.
local TERMINAL_WAIT_MS = 500

---How long the end of Insert mode is waited for: it comes with the next turn of the editor.
local LEAVE_WAIT_MS = 20

---Call it in the step that closes a list whose prompt is in Insert mode, before it closes; does nothing in another
---mode. When the window behind gets the focus before that Insert mode ends, the end moves the cursor there one
---character to the left. It is put back where it happens, to the place it had at that moment, so a jump of the caller,
---before or after, stays.
function M.keep_cursor()
  if not api.nvim_get_mode().mode:find("^i") then
    return
  end
  local group = api.nvim_create_augroup("LibPickKeepCursor", { clear = true })
  local win, buf, at
  api.nvim_create_autocmd("InsertLeavePre", {
    group = group,
    once = true,
    desc = "lib.nvim.pick: where the cursor is before a closed list leaves Insert mode",
    callback = function()
      win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
      at = api.nvim_win_get_cursor(win)
    end,
  })
  api.nvim_create_autocmd("InsertLeave", {
    group = group,
    once = true,
    desc = "lib.nvim.pick: put the cursor back there",
    callback = function()
      if at and api.nvim_get_current_win() == win and api.nvim_get_current_buf() == buf then
        pcall(api.nvim_win_set_cursor, win, at)
      end
    end,
  })
  -- a prompt that opened meanwhile goes on in Insert mode: its end is none of ours. Not with `vim.schedule`: for a list
  -- that is closed from a timer or over RPC that is still before Insert mode ends.
  vim.defer_fn(function()
    pcall(api.nvim_del_augroup_by_id, group)
  end, LEAVE_WAIT_MS)
end

---Say that a choice or a key changed nothing: its list had its one end before, and an engine has brought it back
---(`:Telescope resume`, `Snacks.picker.resume()`, `:FzfLua resume`). Only for something the user did in a list that
---was answered or dismissed. A dismissal is no answer, and a list that its caller closed or replaced has had none.
---@param why? string  what `resumed` of the call gave as the reason, if any
function M.answered_before(why)
  vim.schedule(function()
    vim.notify(
      ("lib.nvim.pick: %s, nothing was done. Open it anew."):format(
        why or "this list has been answered already"
      ),
      vim.log.levels.WARN
    )
  end)
end

---Call `fn` once the terminal mode of a closed list is over, at once when there is none. A list in a terminal is gone
---a moment before its mode is, and the end of that mode takes an Insert mode with it that was started by then.
---@param fn fun()
function M.after_terminal(fn)
  -- in a terminal of the user the mode may be the user's, and stay
  if api.nvim_get_mode().mode ~= "t" or vim.bo.buftype == "terminal" then
    return fn()
  end
  local done, autocmd = false, nil
  local function run()
    if done then
      return
    end
    done = true
    pcall(api.nvim_del_autocmd, autocmd)
    fn()
  end
  autocmd = api.nvim_create_autocmd("ModeChanged", {
    pattern = "t:*",
    once = true,
    desc = "lib.nvim.pick: tell the end of a closed list",
    callback = vim.schedule_wrap(run),
  })
  -- told in any case: every call has its end
  vim.defer_fn(run, TERMINAL_WAIT_MS)
end

return M
