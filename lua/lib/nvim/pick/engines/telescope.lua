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
      previewer = false,
      attach_mappings = function(bufnr, map)
        prompt = bufnr
        require("lib.nvim.bindings.autocmd").create("BufWipeout", call.closed, {
          buffer = bufnr,
          once = true,
          desc = "lib.nvim.pick: the telescope list is gone",
        })
        actions.select_default:replace(function()
          choose()
        end)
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
