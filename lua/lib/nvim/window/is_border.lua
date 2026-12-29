---@module 'lib.nvim.window.is_border'
---Whether a value can be passed to `nvim_open_win` as `border`. For the `border` option of a plugin: a value the
---call would raise on is found by `setup()`, not by the window that fails to open later.
---
---A style name counts when this Neovim knows it (`"bold"` is newer than the others, so Neovim is asked and not its
---version); `""` is no border, like `"none"`. A list has 1, 2, 4 or 8 pieces, repeated round the frame from the
---top-left corner: a character, `{ char }` or `{ char, hl_group }`. A character is empty or one cell wide, and a
---corner is only empty next to an empty edge.
---
---Stricter than `nvim_open_win` in three points: no control character (it would reach the terminal raw; the value may
---come from a file of somebody else), no highlight name Neovim reports an error for (E5248), no table without
---a piece.

local api = vim.api

---@type table<string, true>
local STYLES = {
  [""] = true,
  none = true,
  single = true,
  double = true,
  rounded = true,
  solid = true,
  shadow = true,
}

---@param name string
---@return boolean
local function is_style(name)
  return STYLES[name] == true
    or vim.list_contains(vim.fn.getcompletion("set winborder=", "cmdline"), name)
end

---@param char any
---@return boolean
local function is_char(char)
  return type(char) == "string" and not char:find("%c") and api.nvim_strwidth(char) <= 1
end

---@param hl any A group name or id; nil: none given.
---@return boolean
local function is_highlight(hl)
  if type(hl) == "string" then
    return hl:find("^[%w_.@%-]*$") ~= nil
  end
  return hl == nil or (type(hl) == "number" and hl >= 0 and hl % 1 == 0 and hl < 2 ^ 31)
end

---@param border any
---@return boolean
local function is_border(border)
  if type(border) == "string" then
    return is_style(border)
  end
  if type(border) ~= "table" or not vim.islist(border) then
    return false
  end
  local count = #border
  if count ~= 1 and count ~= 2 and count ~= 4 and count ~= 8 then
    return false
  end

  local chars = {}
  for i, piece in ipairs(border) do
    local char, hl = piece, nil
    if type(piece) == "table" then
      if not vim.islist(piece) or #piece > 2 then
        return false
      end
      char, hl = piece[1], piece[2]
    end
    if not (is_char(char) and is_highlight(hl)) then
      return false
    end
    chars[i] = char
  end

  -- Places 1 to 8 run clockwise from the top-left corner: the odd ones are corners.
  local function at(place)
    return chars[(place - 1) % count + 1]
  end
  for corner = 1, 7, 2 do
    if at(corner) == "" and at(corner + 7) ~= "" and at(corner + 1) ~= "" then
      return false
    end
  end
  return true
end

return is_border
