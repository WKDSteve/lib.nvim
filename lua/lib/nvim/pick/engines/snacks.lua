---@module 'lib.nvim.pick.engines.snacks'
---A list on the picker of snacks.nvim for `lib.nvim.pick.engines`: shows one text, matches another, marks, keys that
---close.

local keep_cursor = require("lib.nvim.pick.engines.closing").keep_cursor

local M = {}

---A list was closed in this very tick: its `:stopinsert` is still to come and would hit the list that replaces it.
local closing = false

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
  for i, key in ipairs(call.keys) do
    local name = "lib_pick_key_" .. i
    actions[name] = chooser(key.run)
    keys[key.key] = { name, mode = { "i", "n" }, desc = key.desc }
  end

  local again = closing
  local function on_show(picker)
    if call.cursor then
      picker.list:view(call.cursor)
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

  local picker = require("snacks.picker").pick({
    title = call.title,
    items = items,
    pattern = call.query,
    format = function(item)
      return { { item.shown } }
    end,
    layout = { preset = "select" },
    main = { current = true },
    -- without rows it would not open, and nothing would report its end
    show_empty = true,
    actions = actions,
    win = { input = { keys = keys }, list = { keys = keys } },
    on_show = (call.cursor or again) and on_show or nil,
    on_close = call.closed,
  })
  if not picker then
    error("snacks.picker opened nothing", 0)
  end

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
