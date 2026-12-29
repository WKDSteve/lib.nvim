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

---fzf-lua's keys for a split, a tab and the quickfix list in a list of files (`actions.files` of the user's setup),
---for the rows of one list. fzf is gone when one of them runs: a row without a file ends the call as a dismissal, and
---of several marked rows a split opens the first.
---@param ctx Lib.Pick.FzfPlaces
---@return table<string, fun(selected: string[])>
function M.place_actions(ctx)
  local own = require("fzf-lua.actions")
  local how = {
    [own.file_split] = "split",
    [own.file_vsplit] = "vsplit",
    [own.file_tabedit] = "tab",
  }
  local lists = { [own.file_sel_to_qf] = "quickfix", [own.file_sel_to_ll] = "loclist" }
  local globals = require("fzf-lua.config").globals
  local bound = {}
  for key, action in pairs(globals.actions and globals.actions.files or {}) do
    local fn = type(action) == "table" and (action.fn or action[1]) or action
    if type(key) == "string" and fn then
      if how[fn] then
        bound[key] = function(selected)
          local rows = ctx.rows(selected)
          if rows[1] then
            ctx.places.open(rows[1], how[fn], ctx.leave)
          end
        end
      elseif lists[fn] then
        bound[key] = function(selected)
          local win = lists[fn] == "loclist" and vim.api.nvim_get_current_win() or nil
          local filled = ctx.places.quickfix(ctx.rows(selected), {
            title = ctx.title,
            text = ctx.text,
            win = win,
          }, ctx.leave)
          if filled then
            vim.cmd(win and "botright lopen" or "botright copen")
          end
        end
      end
    end
  end
  return bound
end

---Tell the line under the cursor whenever fzf goes to another one (its event `focus`), nil when none matches, as an
---action that keeps the list open. skim has no such event.
---fzf can only run a command for an event, and fzf-lua makes that a Neovim of its own, for every row the cursor passes
---(as for its previews). So there is no action for the event `zero`: that comes with every key typed into an empty
---list, while `focus` tells once, without a line, that the list has become empty.
---@param actions table<string, any>  The actions of the call; gets one more.
---@param tell fun(line: string|nil)
---@param start? string  The line fzf is sent to when it has read the list: the first row, which it tells before that, is
---left out.
function M.on_move(actions, tell, start)
  local bin = (require("fzf-lua.config").globals or {}).fzf_bin
  if type(bin) == "string" and vim.fs.basename(vim.fs.normalize(bin)):match("^sk%f[^%w]") then
    return
  end
  actions["focus"] = {
    fn = function(lines)
      local line = lines and lines[1] or ""
      if line == "" then
        return tell(nil)
      end
      local early = start ~= nil and line ~= start
      start = nil
      if not early then
        tell(line)
      end
    end,
    exec_silent = true,
    field_index = "{}",
    desc = "follow the cursor",
  }
end

---The preview of the place of a row, in a window of the editor.
---@param ctx Lib.Pick.FzfPlaces
---@return table previewer
function M.place_previewer(ctx)
  local place = require("lib.nvim.pick.engines.place")
  return {
    _ctor = function()
      local previewer = require("fzf-lua.previewer.builtin").base:extend()
      -- the buffer before stays until the next one is filled
      function previewer:should_clear_preview()
        return false
      end
      function previewer:populate_preview_buf(line)
        local desc = ctx.places.preview(ctx.rows({ line })[1])
        local buf = self:get_tmp_buffer()
        self:set_preview_buf(buf)
        if not vim.api.nvim_buf_is_valid(buf) then
          return
        end
        place.draw(self.win.preview_winid, buf, desc)
        self.win:update_preview_title(" " .. desc.title .. " ")
        self.win:update_preview_scrollbar()
      end
      return previewer
    end,
  }
end

---Close the list of fzf-lua that is open, before the next one opens. fzf-lua would build that into the window of the
---open one and take over its `winopts`, and with them the `on_close` that tells the end of the first list.
function M.close_open()
  local utils = package.loaded["fzf-lua.utils"]
  local list = utils and utils.fzf_winobj and utils.fzf_winobj()
  -- a hidden one has told its end, and fzf-lua drops it itself
  if not list or list.hidden and list:hidden() then
    return
  end
  -- closed already, by a key or its owner, and its `on_close` raised, or is what opens the next list
  local over = list.closing
  local fine, err = pcall(list.close, list)
  if over or not fine then
    -- the `on_close` of somebody else's list: fzf-lua stops there and still takes the list for the open one. The next
    -- would be built into a window that is gone, and so would every other one
    local winopts = list.winopts or {}
    local on_close = winopts.on_close
    list.closing, winopts.on_close = nil, nil
    pcall(list.close, list)
    winopts.on_close = on_close
  end
  if not fine then
    vim.notify(
      "lib.nvim.pick: closing the open fzf-lua list failed: " .. tostring(err),
      vim.log.levels.WARN
    )
  end
  -- fzf-lua closes it once more when its fzf ends, and would forget the one that is open by then
  list.closing = true
end

---@param call Lib.Pick.EngineCall
---@return Lib.Pick.EngineView
function M.open(call)
  -- the place of a row travels in a hidden field, so equal texts stay apart
  local lines = {}
  for i, row in ipairs(call.rows) do
    lines[i] = row.shown .. "\t" .. i
  end

  ---@param selected string[]|nil
  ---@return integer[]
  local function rows_of(selected)
    local rows = {}
    for _, line in ipairs(selected or {}) do
      rows[#rows + 1] = tonumber(line:match("\t(%d+)$"))
    end
    table.sort(rows)
    return rows
  end
  local function chooser(run)
    return function(selected)
      local places = rows_of(selected)
      call.choose(places[1], #places > 1 and places or {}, run)
    end
  end
  local places = call.places
    and {
      places = call.places,
      rows = rows_of,
      text = function(row)
        return call.rows[row].shown
      end,
      title = call.title,
      leave = call.leave,
    }
  local actions = places and M.place_actions(places) or {}
  -- one of the caller's, or <CR>, is the caller's
  actions["enter"], actions["default"] = nil, chooser()
  for _, key in ipairs(call.keys) do
    actions[fzf_key(key.key)] = chooser(key.run)
  end

  if call.moved then
    M.on_move(actions, function(line)
      call.moved(line and rows_of({ line })[1])
      -- with words typed ahead the row of that number is any other one
    end, (call.query or "") == "" and lines[call.cursor] or nil)
  end

  M.close_open()
  local created, window = false, nil
  local co = require("fzf-lua").fzf_exec(lines, {
    prompt = call.title .. "> ",
    query = call.query,
    fzf_opts = {
      [call.marks and "--multi" or "--no-multi"] = true,
      ["--delimiter"] = "\\t",
      ["--with-nth"] = "1",
    },
    previewer = places and M.place_previewer(places) or nil,
    keymap = call.cursor and { fzf = { load = ("pos(%d)"):format(call.cursor) } } or nil,
    winopts = {
      on_create = function()
        if created then
          call.reopened()
        end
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
