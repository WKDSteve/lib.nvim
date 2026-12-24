---@module 'lib.nvim.buffer.hold'
--- Hold a place or a range of a buffer while an answer is awaited (a prompt, a
--- picker, a process), and ask afterwards where it is by now.
---
---   local hold = require("lib.nvim.buffer.hold")
---
---   local cursor = vim.api.nvim_win_get_cursor(0)
---   local release = hold(buf, { cursor[1] - 1, cursor[2] })
---   vim.ui.input({ prompt = "Name: " }, function(name)
---     local pos = release()               -- first, also when it was cancelled
---     if name and pos then
---       vim.api.nvim_buf_set_text(buf, pos[1], pos[2], pos[3], pos[4], { name })
---     end
---   end)
---
--- Positions are those of `nvim_buf_set_text`: 0-based lines, byte columns, the
--- end exclusive.
---
--- * A range (`from` to `to`) moves along with edits around it. It is lost (nil)
---   when its own text was changed or deleted, also when the same text stands
---   there again (undo, a formatter that writes the whole buffer).
--- * A place (no `to`, or the same as `from`) moves along with its line and with
---   what is typed in it. It is lost when the line was deleted or replaced.
---   Replaced means that all of its text went in one edit (`cc`, `setline()`,
---   `:s/.*/x/`); what is written into an empty line counts as typed. When such
---   a line, empty at first and then filled, is replaced with `cc`, Neovim 0.12
---   still answers the place in that line, 0.11 nil.
--- * Both are lost when the buffer is deleted, unloaded or read again (`:edit!`,
---   a file changed on disk).
---   When in doubt the answer is nil: better no edit than one in the wrong place.
---
--- Call `release` on every way out, the cancelled one too: it removes the marks.
--- They are invisible and in a namespace of their own, so one that is never
--- released does no harm. A second call answers nil.

local api = vim.api

local ns = api.nvim_create_namespace("lib.nvim.buffer.hold")

---A mark that is removed as soon as all it covers is deleted, and that undo does not bring back.
---@param buf integer
---@param from integer[]
---@param to integer[]
---@param grows boolean Text inserted at either end belongs to it
---@return integer id
local function cover(buf, from, to, grows)
  return api.nvim_buf_set_extmark(buf, ns, from[1], from[2], {
    end_row = to[1],
    end_col = to[2],
    right_gravity = not grows,
    end_right_gravity = grows,
    invalidate = true,
    undo_restore = false,
  })
end

---Where the mark is, nil when it was removed.
---@param buf integer
---@param id integer
---@return integer[]|nil
local function position(buf, id)
  local mark = api.nvim_buf_get_extmark_by_id(buf, ns, id, { details = true })
  local details = mark[3]
  if not details then
    return nil
  end
  return { mark[1], mark[2], details.end_row or mark[1], details.end_col or mark[2] }
end

---@param buf integer
---@param from integer[]
---@param to integer[]
---@return integer[] ids
---@return fun(): integer[]|nil locate
local function hold_range(buf, from, to)
  local text = api.nvim_buf_get_text(buf, from[1], from[2], to[1], to[2], {})
  local id = cover(buf, from, to, false)
  return { id }, function()
    local at = position(buf, id)
    if not at or at[3] < at[1] or (at[3] == at[1] and at[4] < at[2]) then
      return nil
    end
    -- With the last line of the buffer gone, the mark ends one line behind the text.
    if at[3] >= api.nvim_buf_line_count(buf) then
      return nil
    end
    return vim.deep_equal(api.nvim_buf_get_text(buf, at[1], at[2], at[3], at[4], {}), text) and at
      or nil
  end
end

---A mark without length is not removed with the text around it, so the line is covered by a second one.
---@param buf integer
---@param from integer[]
---@return integer[] ids
---@return fun(): integer[]|nil locate
local function hold_place(buf, from)
  local row = from[1]
  local length = #api.nvim_buf_get_lines(buf, row, row + 1, true)[1]
  local place = api.nvim_buf_set_extmark(buf, ns, row, from[2], {})
  -- An empty line has no text to cover. Neovim 0.12 removes a mark over nothing also with the line above, and one over
  -- the line break only with the line; 0.11 has it the other way round.
  local line_end = { row, length }
  if length == 0 and vim.fn.has("nvim-0.12") == 1 then
    line_end = { row + 1, 0 }
  end
  local line = cover(buf, { row, 0 }, line_end, true)
  return { place, line }, function()
    return position(buf, line) and position(buf, place)
  end
end

---@param buf integer 0 for the current buffer
---@param from integer[] { line, column }, 0-based, the column in bytes
---@param to? integer[] { line, column }, exclusive; without it `from` is a place, not a range
---@return fun(): integer[]|nil release { line, column, end line, end column } as it is now, or nil when it is lost
return function(buf, from, to)
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  local ids, locate
  if to and (to[1] ~= from[1] or to[2] ~= from[2]) then
    ids, locate = hold_range(buf, from, to)
  else
    ids, locate = hold_place(buf, from)
  end
  local released, read_again = false, false
  -- Marks outlive a buffer that is read again (`:edit!`, `:checktime`), at places that mean nothing any more.
  local function on_reload()
    read_again = true
  end
  api.nvim_buf_attach(buf, false, {
    on_reload = on_reload,
    on_detach = on_reload,
    on_lines = function()
      return released -- true detaches
    end,
  })
  return function()
    if released then
      return nil
    end
    released = true
    if not api.nvim_buf_is_loaded(buf) then
      return nil
    end
    local at = not read_again and locate() or nil
    for _, id in ipairs(ids) do
      api.nvim_buf_del_extmark(buf, ns, id)
    end
    return at
  end
end
