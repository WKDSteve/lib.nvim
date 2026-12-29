---@module 'lib.nvim.pick.engines.telescope'
---A list on telescope.nvim for `lib.nvim.pick.engines`: shows one text, matches another, marks, keys that close.

local M = {}

---Telescope marks the match in the shown text without asking whether it is there: fzy then marks a whole row that
---happens to be as long as the query. A row whose shown text does not match gets no marks.
---@param sorter table
---@return table
local function marks_only_matches(sorter)
  if type(sorter.highlighter) ~= "function" then
    return sorter
  end
  local function same(score)
    return score
  end
  local function filtered()
    return -1
  end
  return setmetatable({
    highlighter = function(self, prompt, display)
      local entry = { ordinal = display, display = display, index = 1 }
      local ok, score = pcall(sorter.scoring_function, self, prompt, display, entry, same, filtered)
      if ok and score == -1 then
        return {}
      end
      return sorter.highlighter(self, prompt, display)
    end,
  }, { __index = sorter })
end

---Telescope's own actions for a split, a tab and the quickfix list, for the rows of one list. The actions are
---replaced, not their default keys: a key of the user on one of them does the same. Call it in `attach_mappings`.
---@param prompt integer
---@param ctx Lib.Pick.TelescopePlaces
function M.place_actions(prompt, ctx)
  local actions = require("telescope.actions")
  local set = require("telescope.actions.set")
  local state = require("telescope.actions.state")
  local refused = false

  local function mine(bufnr)
    return bufnr == prompt
  end
  local function leave(how, run)
    local left = ctx.leave(how, run)
    if left then
      ctx.close()
    end
    return left
  end
  ---@param picker table
  ---@param marked boolean
  ---@return integer[]
  local function rows_of(picker, marked)
    local rows = {}
    if marked then
      for _, entry in ipairs(picker:get_multi_selection()) do
        rows[#rows + 1] = ctx.row(entry)
      end
      table.sort(rows)
    else
      for entry in picker.manager:iter() do
        rows[#rows + 1] = ctx.row(entry)
      end
    end
    return rows
  end

  -- every one of them ends here: `select_vertical`, `file_split`, `select_drop`, ...
  set.edit:replace_if(mine, function(bufnr, how)
    local picker = state.get_current_picker(bufnr)
    local entry = picker and picker:get_selection()
    if entry then
      ctx.places.open(ctx.row(entry), how, leave)
    end
  end)
  for _, target in ipairs({ "qflist", "loclist" }) do
    for _, verb in ipairs({ "send", "add" }) do
      for _, which in ipairs({ "", "selected_", "smart_" }) do
        local name = which == "smart_" and ("smart_%s_to_%s"):format(verb, target)
          or ("%s_%sto_%s"):format(verb, which, target)
        actions[name]:replace_if(mine, function(bufnr)
          local picker = state.get_current_picker(bufnr)
          local marked = which == "selected_"
            or which == "smart_" and #picker:get_multi_selection() > 0
          refused = not ctx.places.quickfix(rows_of(picker, marked), {
            title = ("%s (%s)"):format(ctx.title, picker:_get_prompt()),
            text = ctx.text,
            add = verb == "add",
            win = target == "loclist" and picker.original_win_id or nil,
          }, leave)
          vim.schedule(function()
            refused = false
          end)
        end)
      end
    end
    -- the second half of telescope's own key: nothing was put there, so nothing is to be seen there
    actions["open_" .. target]:replace_if(function(bufnr)
      return mine(bufnr) and refused
    end, function() end)
  end
end

---Tell the entry under the cursor whenever telescope sets it. It has no event for that, and the cursor stays in the
---prompt; telescope's own colorscheme picker wraps the same function. Call it in `attach_mappings`: the picker that
---`:Telescope resume` makes is another one.
---@param prompt integer
---@param tell fun(entry: table|nil) nil: no row matches what is typed
function M.on_move(prompt, tell)
  local picker = require("telescope.actions.state").get_current_picker(prompt)
  local set_selection = picker.set_selection
  function picker:set_selection(...)
    set_selection(self, ...)
    tell(self:get_selection())
  end
end

---The preview of the place of a row.
---@param ctx Lib.Pick.TelescopePlaces
---@return table
function M.place_previewer(ctx)
  local place = require("lib.nvim.pick.engines.place")
  return require("telescope.previewers").new_buffer_previewer({
    title = "File Preview",
    dyn_title = function(_, entry)
      return ctx.places.preview(ctx.row(entry)).title
    end,
    define_preview = function(self, entry)
      local desc = ctx.places.preview(ctx.row(entry))
      local win, buf = self.state.winid, self.state.bufnr
      place.draw(win, buf, desc)
      -- telescope shows the buffer in the next step
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(buf) then
          place.show_line(win, buf, desc.line)
        end
      end)
    end,
  })
end

---@param call Lib.Pick.EngineCall
---@return Lib.Pick.EngineView
function M.open(call)
  local actions = require("telescope.actions")
  local state = require("telescope.actions.state")
  local prompt

  -- of this picker: `get_selected_entry()` is one global for all, and names the last one's until this list is there
  local function picker()
    return prompt and state.get_current_picker(prompt) or nil
  end
  local function current()
    local p = picker()
    local entry = p and p:get_selection()
    return entry and entry.value.index or nil
  end
  local function marked()
    local p = picker()
    return p
        and vim.tbl_map(function(entry)
          return entry.value.index
        end, p:get_multi_selection())
      or {}
  end
  local function close()
    if prompt and vim.api.nvim_buf_is_valid(prompt) then
      actions.close(prompt)
    end
  end
  local function choose(run)
    call.choose(current(), marked(), run)
    close()
  end

  ---@type Lib.Pick.TelescopePlaces
  local places = {
    -- without places the actions say so: telescope would open a file named like the text of the row
    places = call.places or require("lib.nvim.pick.engines.place").none(),
    row = function(entry)
      return entry.value.index
    end,
    text = function(row)
      return call.rows[row].shown
    end,
    title = call.title,
    leave = call.leave,
    close = close,
  }

  require("telescope.pickers")
    .new({}, {
      prompt_title = call.title,
      default_text = call.query,
      default_selection_index = call.cursor,
      finder = require("telescope.finders").new_table({
        results = call.rows,
        entry_maker = function(row)
          return { value = row, display = row.shown, ordinal = row.ordinal }
        end,
      }),
      sorter = marks_only_matches(require("telescope.config").values.generic_sorter({})),
      previewer = call.places and M.place_previewer(places) or false,
      attach_mappings = function(bufnr, map)
        local again = prompt ~= nil -- `:Telescope resume` asks for the keys once more
        prompt = bufnr
        if again then
          call.reopened()
        end
        require("lib.nvim.bindings.autocmd").create("BufWipeout", function()
          -- not the end of the list that has come in its place
          if bufnr == prompt then
            call.closed()
          end
        end, {
          buffer = bufnr,
          once = true,
          desc = "lib.nvim.pick: the telescope list is gone",
        })
        actions.select_default:replace(function()
          choose()
        end)
        M.place_actions(bufnr, places)
        if call.moved then
          M.on_move(bufnr, function(entry)
            call.moved(entry and entry.value.index)
          end)
        end
        if call.mark_key then
          map({ "i", "n" }, call.mark_key, function()
            actions.toggle_selection(bufnr)
            actions.move_selection_worse(bufnr)
          end, { desc = "mark the row", nowait = true })
        end
        for _, key in ipairs(call.keys) do
          map({ "i", "n" }, key.key, function()
            choose(key.run)
          end, { desc = key.desc })
        end
        return true
      end,
    })
    :find()

  return {
    current = current,
    marked = marked,
    close = close,
    query = function()
      local p = picker()
      return p and p:_get_prompt() or nil
    end,
  }
end

return M
