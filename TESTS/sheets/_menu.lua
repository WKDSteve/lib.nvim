-- TESTS/sheets/_menu.lua -- for the sheets of the right-click menu, loaded inside the child editor
-- (`dofile("TESTS/sheets/_menu.lua")`): ui.nvim's menu on <RightMouse>, real clicks through the input queue, and the
-- rows of the menu as they stand on the screen. lib.nvim draws that menu (`contextmenu`, `ui/kit/menu`); what is in
-- it comes from the plugins.

vim.o.mouse = "a"
vim.o.laststatus = 0
vim.o.ruler = false
vim.o.wrap = false
vim.o.timeoutlen = 300

---One mouse click (0-based screen cell).
local function click(button, row, col)
  vim.api.nvim_input_mouse(button, "press", "", 0, row, col)
  vim.api.nvim_input_mouse(button, "release", "", 0, row, col)
end

---The menu window, nil when none is open.
local function menu_win()
  local win = vim.api.nvim_get_current_win()
  return vim.api.nvim_win_get_config(win).relative ~= "" and win or nil
end

---The rows of the open menu: the line, and where its text begins on the screen (0-based cells).
local function rows()
  local win = menu_win()
  if not win then
    return {}, 0
  end
  local info = vim.fn.getwininfo(win)[1]
  local border = vim.api.nvim_win_get_config(win).border and 1 or 0
  local out = {}
  for i, line in ipairs(vim.api.nvim_buf_get_lines(info.bufnr, 0, -1, false)) do
    out[i] = { line = line, row = info.winrow - 1 + border + i - 1, col = info.wincol - 1 + border }
  end
  return out, info.width
end

---The row of entry `label` and the cell its label begins at. A label is a whole column: blanks around it.
local function find(label)
  for _, r in ipairs((rows())) do
    local at = (r.line .. "  "):find(" " .. label .. "  ", 1, true)
    if at then
      return r, vim.fn.strdisplaywidth(r.line:sub(1, at))
    end
  end
  return nil
end

---Open the menu with a right click on the first `text` of the buffer.
function _G.right_click(text)
  for lnum, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    local at = line:find(text, 1, true)
    if at then
      local pos = vim.fn.screenpos(0, lnum, at)
      return click("right", pos.row - 1, pos.col - 1)
    end
  end
  error("not in the buffer: " .. text)
end

---Click the entry `label`.
function _G.pick(label)
  local r, col = find(label)
  assert(r, "no entry " .. label)
  click("left", r.row, r.col + col)
end

function _G.has(label)
  return (find(label)) ~= nil
end

function _G.menu_open()
  return menu_win() ~= nil
end

---Check the open menu, an error names all that is wrong: every entry of `labels` is there with an icon of the Nerd
---Font in front of it, all labels begin in the same column, every entry is as wide as the window, and the screen shows
---the label where the row says it is.
---@param labels string[]
function _G.check(labels)
  local out = {}
  local all, width = rows()
  for _, r in ipairs(all) do
    -- (a divider between two groups ends one cell before the edge, as it begins one behind it)
    if r.line:find("%w") and vim.fn.strdisplaywidth(r.line) ~= width then
      out[#out + 1] = ("%d cells of %d: %q"):format(vim.fn.strdisplaywidth(r.line), width, r.line)
    end
  end
  local column
  for _, label in ipairs(labels) do
    local r, col = find(label)
    if not r then
      out[#out + 1] = "missing: " .. label
    else
      column = column or col
      if col ~= column then
        out[#out + 1] = ("%s begins in column %d, not %d"):format(label, col, column)
      end
      local icon = vim.fn.screenstring(r.row + 1, r.col + col - 1)
      local code = icon ~= "" and vim.fn.char2nr(icon) or 0
      if code < 0xE000 then -- the glyphs of a Nerd Font are in the private use areas
        out[#out + 1] = ("%s has no icon: %q"):format(label, icon)
      end
      if vim.fn.screenstring(r.row + 1, r.col + col + 1) ~= vim.fn.strcharpart(label, 0, 1) then
        out[#out + 1] = label .. " is not where its row says"
      end
    end
  end
  assert(#out == 0, table.concat(out, "; "))
end

vim.g.have_nerd_font = true
require("ui.menu").setup({ key = false, prewarm = false })
