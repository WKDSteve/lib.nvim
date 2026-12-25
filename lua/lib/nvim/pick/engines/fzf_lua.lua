---@module 'lib.nvim.pick.engines.fzf_lua'
---A list on fzf-lua for `lib.nvim.pick.engines`. fzf is a process of its own that matches what it shows: the text to
---match counts only where it is the shown one, and the open list does not say what is under its cursor, marked or typed.

local M = {}

local NAMES = { cr = "enter", ["return"] = "enter", bs = "bspace", del = "delete" }

---`<M-s>` in the words of fzf: `alt-s`.
---@param key string
---@return string
local function fzf_key(key)
  local rest, has = key:lower():match("^<(.+)>$"), {}
  while rest:match("^[macs]%-.") do
    has[rest:sub(1, 1)] = true
    rest = rest:sub(3)
  end
  return (has.c and "ctrl-" or "")
    .. ((has.m or has.a) and "alt-" or "")
    .. (has.s and "shift-" or "")
    .. (NAMES[rest] or rest)
end

---@param call Lib.Pick.EngineCall
---@return Lib.Pick.EngineView
function M.open(call)
  -- the place of a row travels in a hidden field, so equal texts stay apart
  local lines = {}
  for i, row in ipairs(call.rows) do
    lines[i] = row.shown .. "\t" .. i
  end

  local function chooser(run)
    return function(selected)
      local places = {}
      for _, line in ipairs(selected or {}) do
        places[#places + 1] = tonumber(line:match("\t(%d+)$"))
      end
      table.sort(places)
      call.choose(places[1], #places > 1 and places or {}, run)
    end
  end
  local actions = { ["default"] = chooser() }
  for _, key in ipairs(call.keys) do
    actions[fzf_key(key.key)] = chooser(key.run)
  end

  local created, window = false, nil
  local co = require("fzf-lua").fzf_exec(lines, {
    prompt = call.title .. "> ",
    query = call.query,
    fzf_opts = {
      [call.marks and "--multi" or "--no-multi"] = true,
      ["--delimiter"] = "\\t",
      ["--with-nth"] = "1",
    },
    keymap = call.cursor and { fzf = { load = ("pos(%d)"):format(call.cursor) } } or nil,
    winopts = {
      on_create = function()
        created = true
        local winobj = require("fzf-lua.utils").fzf_winobj
        window = winobj and winobj() or nil
      end,
      on_close = call.closed,
    },
    actions = actions,
  })
  -- fzf-lua reports its own errors and returns: a list that waits for the user is a coroutine that is not over
  if type(co) == "thread" and coroutine.status(co) == "dead" or not co and not created then
    error("fzf-lua opened nothing", 0)
  end

  return {
    close = function()
      if not window then
        return require("fzf-lua").win.close()
      end
      -- not `win.close()`: that closes the list fzf-lua knows as the open one, and it can have forgotten this one
      window:close()
      -- it does so when the fzf of a closed list ends, a moment later: it closes that window once more and forgets
      -- the one that is open by then. Marked as closing, the second time does nothing.
      window.closing = true
    end,
  }
end

return M
