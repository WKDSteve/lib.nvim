-- TESTS/ui_kit_preview_buffer_spec.lua — what `:KitPreview` leaves behind: nothing.
--
-- `:tabnew` opened the playground's tab on an empty buffer without a name, and that one stayed in the buffer list
-- after every close. The buffers of the user are never touched, also when they are empty and without a name or hold
-- text nobody saved.

return function(H)
  local eq, ok = H.eq, H.ok
  local api = vim.api
  local preview = require("lib.nvim.ui.kit.preview")
  local installed = preview._command_installed

  ---@return table<integer, true>
  local function buffers()
    local out = {}
    for _, b in ipairs(api.nvim_list_bufs()) do
      out[b] = true
    end
    return out
  end

  ---The buffers there are now and were not in `before`, and the other way round.
  ---@param before table<integer, true>
  ---@return string
  local function difference(before)
    local out, now = {}, buffers()
    for b in pairs(now) do
      if not before[b] then
        out[#out + 1] = "+" .. b .. " " .. vim.inspect(api.nvim_buf_get_name(b))
      end
    end
    for b in pairs(before) do
      if not now[b] then
        out[#out + 1] = "-" .. b
      end
    end
    return table.concat(out, ", ")
  end

  -- typed, not `normal!`: `q` is a mapping of the playground
  local function press_q()
    api.nvim_feedkeys("q", "xt", false)
  end

  local start_tab = api.nvim_get_current_tabpage()
  local start_buf = api.nvim_get_current_buf()
  -- the user's own: an empty one without a name, and one with text that is not saved
  local empty = api.nvim_create_buf(true, false)
  local written = api.nvim_create_buf(true, false)
  api.nvim_buf_set_lines(written, 0, -1, false, { "not saved" })

  local passed, err = pcall(function()
    local ways = {
      ["q in the config window"] = press_q,
      ["q in the preview window"] = function()
        vim.cmd("wincmd l")
        press_q()
      end,
      [":q in both windows"] = function()
        vim.cmd("quit")
        vim.cmd("quit")
      end,
      [":q in one, q in the other"] = function()
        vim.cmd("quit")
        press_q()
      end,
      [":tabclose"] = function()
        vim.cmd("tabclose")
      end,
    }
    for name, close in pairs(ways) do
      for _, from in ipairs({ empty, written }) do
        api.nvim_win_set_buf(0, from)
        local before = buffers()
        local config_buf, preview_buf = preview.open()
        eq(#api.nvim_list_tabpages(), 2, name .. ": the playground has a tab of its own")
        eq(vim.bo[config_buf].buflisted, false, name .. ": its buffers are not listed")
        close()
        eq(#api.nvim_list_tabpages(), 1, name .. ": the tab is closed")
        eq(difference(before), "", name .. ": the buffers are those from before")
        eq(api.nvim_buf_is_valid(preview_buf), false, name .. ": the gallery is gone")
        eq(api.nvim_get_current_buf(), from, name .. ": back where it was opened")
      end
    end

    -- as the last tab: `:tabclose` refuses it, the window goes back to the user's buffer
    for _, first in ipairs({ "nothing", "config window" }) do
      api.nvim_win_set_buf(0, written)
      local wrap, painted = vim.wo.wrap, vim.wo.winhighlight
      local before = buffers()
      preview.open()
      vim.cmd("tabonly")
      if first == "config window" then
        vim.cmd("quit")
      end
      press_q()
      local name = "last tab, closed before: " .. first
      eq(#api.nvim_list_tabpages(), 1, name)
      eq(#api.nvim_tabpage_list_wins(0), 1, name .. ": one window is left")
      eq(api.nvim_get_current_buf(), written, name .. ": on the buffer it was opened from")
      eq(difference(before), "", name .. ": the buffers are those from before")
      eq(vim.wo.wrap, wrap, name .. ": with the window options from before")
      eq(vim.wo.winhighlight, painted, name .. ": and its colors")
    end

    -- the buffer it was opened from is gone meanwhile: another one of the user's
    api.nvim_win_set_buf(0, api.nvim_create_buf(true, false))
    local gone = api.nvim_get_current_buf()
    preview.open()
    vim.cmd("tabonly")
    api.nvim_buf_delete(gone, { force = true })
    local before = buffers()
    press_q()
    ok(before[api.nvim_get_current_buf()], "last tab: a buffer the user has, not a new one")
    eq(vim.bo.buflisted, true, "last tab: a listed one")

    eq(
      table.concat(api.nvim_buf_get_lines(written, 0, -1, false), "|"),
      "not saved",
      "the text of the user is untouched"
    )
    eq(vim.bo[written].modified, true, "and still marked as not saved")
    ok(api.nvim_buf_is_valid(empty), "the empty buffer of the user is still there")
  end)

  while #api.nvim_list_tabpages() > 1 do
    vim.cmd("tabclose!")
  end
  if api.nvim_tabpage_is_valid(start_tab) then
    api.nvim_set_current_tabpage(start_tab)
  end
  if api.nvim_buf_is_valid(start_buf) then
    api.nvim_win_set_buf(0, start_buf)
  end
  for _, b in ipairs({ empty, written }) do
    pcall(api.nvim_buf_delete, b, { force = true })
  end
  if not installed then
    pcall(api.nvim_del_user_command, "KitPreview")
    preview._command_installed = nil
  end
  if not passed then
    error(err, 0)
  end
end
