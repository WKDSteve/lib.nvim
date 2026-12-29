---@module 'lib.nvim.pick.engines.snacks'
---A list on the picker of snacks.nvim for `lib.nvim.pick.engines`: shows one text, matches another, marks, keys that
---close.

local keep_cursor = require("lib.nvim.pick.engines.closing").keep_cursor

local M = {}

---A list was closed in this very tick: its `:stopinsert` is still to come and would hit the list that replaces it.
local closing = false

---The actions of snacks that cannot do without a file.
local NEEDS_FILE = { jump = true, edit = true, qflist = true, qflist_all = true, loclist = true }

---The actions of snacks for a split, a tab and the quickfix list, for the rows of one list. By their names, so a key
---of the user on one of them does the same.
---@param ctx Lib.Pick.SnacksPlaces
---@return table<string, fun(picker: table)>
function M.place_actions(ctx)
  local actions = {}
  ---@param picker table
  local function leaving(picker)
    return function(how, run)
      local left = ctx.leave(how, run)
      if left then
        ctx.close(picker)
      end
      return left
    end
  end
  for how, names in pairs({
    edit = { "jump", "edit" },
    split = { "split", "edit_split" },
    vsplit = { "vsplit", "edit_vsplit" },
    tab = { "tab", "edit_tab" },
    drop = { "drop" },
    tabdrop = { "tabdrop" },
  }) do
    for _, name in ipairs(names) do
      actions[name] = function(picker)
        local item = picker:current()
        if item then
          -- `pick_win` in front of it has chosen a window
          ctx.places.open(ctx.row(item), how, leaving(picker), picker.main)
        end
      end
    end
  end
  for name, target in pairs({ qflist = false, qflist_all = false, loclist = true }) do
    actions[name] = function(picker)
      local marked = name ~= "qflist_all" and picker:selected() or {}
      local rows = vim.tbl_map(ctx.row, #marked > 0 and marked or picker:items())
      if #marked > 0 then
        table.sort(rows)
      end
      local win = target and picker.main or nil
      local filled = ctx.places.quickfix(rows, {
        title = ("%s (%s)"):format(ctx.title, picker.input:get()),
        text = ctx.text,
        win = win,
      }, leaving(picker))
      if filled then
        vim.cmd(win and "botright lopen" or "botright copen")
      end
    end
  end
  return actions
end

---Tell the row under the cursor of a picker, nil when nothing matches what is typed. While snacks still searches an
---empty list says nothing: it is asked again.
---@param picker table
---@param tell fun(item: table|nil)
function M.tell_row(picker, tell)
  local item = picker:current()
  if item or not picker:is_active() then
    return tell(item)
  end
  vim.defer_fn(function()
    if not picker.closed then
      M.tell_row(picker, tell)
    end
  end, 30)
end

---The preview of the place of a row.
---@param ctx Lib.Pick.SnacksPlaces
---@return fun(ctx: table)
function M.place_preview(ctx)
  local place = require("lib.nvim.pick.engines.place")
  return function(shown)
    local desc = ctx.places.preview(ctx.row(shown.item))
    local preview = shown.preview
    preview:reset()
    preview:set_lines(desc.lines)
    if desc.ft then
      preview:highlight({ ft = desc.ft })
    end
    preview:set_title(desc.title)
    place.show_line(preview.win.win, preview.win.buf, desc.line)
  end
end

---@param call Lib.Pick.EngineCall
---@return Lib.Pick.EngineView
function M.open(call)
  local items = {}
  for i, row in ipairs(call.rows) do
    items[i] = { text = row.ordinal, shown = row.shown, row = i }
  end

  local function current(picker)
    local item = picker:current()
    return item and item.row or nil
  end
  local function marked(picker)
    return vim.tbl_map(function(item)
      return item.row
    end, picker:selected())
  end
  local function chooser(run)
    return function(picker)
      call.choose(current(picker), marked(picker), run)
      keep_cursor()
      picker:close()
    end
  end

  local actions, keys = { confirm = chooser() }, {}
  if call.mark_key then
    keys[call.mark_key] = { "select_and_next", mode = { "i", "n" } }
  end
  for i, key in ipairs(call.keys) do
    local name = "lib_pick_key_" .. i
    actions[name] = chooser(key.run)
    keys[key.key] = { name, mode = { "i", "n" }, desc = key.desc }
  end

  ---@type Lib.Pick.SnacksPlaces
  local places = {
    places = call.places or require("lib.nvim.pick.engines.place").none(),
    row = function(item)
      return item.row
    end,
    text = function(row)
      return call.rows[row].shown
    end,
    title = call.title,
    leave = call.leave,
    close = function(picker)
      keep_cursor()
      picker:close()
    end,
  }
  for name, action in pairs(M.place_actions(places)) do
    -- without places a key for a split or a tab is <CR> to snacks; the others raise, or list rows that are no files
    if not actions[name] and (call.places or NEEDS_FILE[name]) then
      actions[name] = action
    end
  end

  local again = closing
  local placed = false -- snacks tells its first row before it is sent to the row of the call
  local picker ---@type table|nil
  local function tell_row(item)
    call.moved(item and item.row)
  end
  local function on_show(shown)
    if picker and shown ~= picker then
      -- `Snacks.picker.resume()` makes a new one of the same options
      call.reopened()
    end
    picker = shown
    if call.cursor then
      picker.list:view(call.cursor)
    end
    if call.moved then
      placed = true
      M.tell_row(picker, tell_row)
    end
    if again then
      vim.schedule(function()
        if picker.input.win:valid() and vim.api.nvim_get_current_win() == picker.input.win.win then
          -- typed, and out of Insert mode first: `:startinsert` does nothing while the `:stopinsert` is on its way
          vim.api.nvim_feedkeys(vim.keycode("<C-\\><C-n><Cmd>startinsert!<CR>"), "n", false)
        end
      end)
    end
  end

  local opened = require("snacks.picker").pick({
    title = call.title,
    items = items,
    pattern = call.query,
    format = function(item)
      return { { item.shown } }
    end,
    -- with places as snacks shows files, else without room for a preview
    layout = not call.places and { preset = "select" } or nil,
    preview = call.places and M.place_preview(places) or nil,
    main = { current = true },
    -- without rows it would not open, and nothing would report its end
    show_empty = true,
    actions = actions,
    win = { input = { keys = keys }, list = { keys = keys } },
    on_show = on_show,
    on_change = call.moved and function(changed)
      if placed then
        M.tell_row(changed, tell_row)
      end
    end or nil,
    on_close = call.closed,
  })
  if not opened then
    error("snacks.picker opened nothing", 0)
  end
  picker = opened

  return {
    current = function()
      return current(picker)
    end,
    marked = function()
      return marked(picker)
    end,
    close = function()
      closing = true
      vim.schedule(function()
        closing = false
      end)
      keep_cursor()
      picker:close()
    end,
    query = function()
      return picker.input:get()
    end,
  }
end

return M
