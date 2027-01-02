-- TESTS/ui_kit_preview_gallery_spec.lua — what the gallery of `:KitPreview` draws.
--
-- The row of the confirm buttons had no right side, and the hint below the boxes was longer than half a screen,
-- which the gallery's window cuts (it does not wrap).

return function(H)
  local eq, ok = H.eq, H.ok
  local api = vim.api
  local preview = require("lib.nvim.ui.kit.preview")

  ---@param preset string
  ---@return string[]
  local function gallery(preset)
    local config, out = api.nvim_create_buf(false, true), api.nvim_create_buf(false, true)
    api.nvim_buf_set_lines(config, 0, -1, false, { ("return %q"):format(preset) })
    local passed, err = pcall(preview.render, config, out)
    local lines = api.nvim_buf_get_lines(out, 0, -1, false)
    for _, b in ipairs({ config, out }) do
      api.nvim_buf_delete(b, { force = true })
    end
    ok(passed, preset .. ": " .. tostring(err))
    return lines
  end

  local SIDES = {
    rounded = { "╭", "│", "╰" },
    solid = { "┌", "│", "└" },
    double = { "╔", "║", "╚" },
    ascii = { "+", "|", "+" },
  }
  for preset, side in pairs(SIDES) do
    local boxes, inside, width = 0, false, nil
    for _, line in ipairs(gallery(preset)) do
      local first = vim.fn.strcharpart(line, 0, 1)
      if not inside and first == side[1] then
        inside, width = true, vim.fn.strdisplaywidth(line)
      elseif inside then
        eq(vim.fn.strdisplaywidth(line), width, ("%s: as wide as its box: %s"):format(preset, line))
        if first == side[3] then
          inside, boxes = false, boxes + 1
        else
          eq(first, side[2], ("%s: the left side of %s"):format(preset, line))
          eq(line:sub(-#side[2]), side[2], ("%s: the right side of %s"):format(preset, line))
        end
      end
    end
    eq(boxes, 3, preset .. ": note, select and confirm are whole boxes")
  end

  -- 80 columns, two windows with a separator
  for _, preset in ipairs({ "rounded", "minimal" }) do
    local lines = gallery(preset)
    local hint = table.concat(lines, "\n")
    ok(hint:find("q = close", 1, true) ~= nil, preset .. ": the hint names q")
    ok(hint:find("<Tab> cycles presets", 1, true) ~= nil, preset .. ": the hint names <Tab>")
    for i = 2, #lines do
      ok(
        vim.fn.strdisplaywidth(lines[i]) <= 39,
        ("%s: fits half a screen: %s"):format(preset, lines[i])
      )
    end
  end
end
