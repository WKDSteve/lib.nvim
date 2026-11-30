-- Test code: when something here comes back nil, this file must crash and
-- name it rather than silently skip -- see TESTS/ui_kit_spec.lua's header.
---@diagnostic disable: need-check-nil
-- TESTS/ui_kit_input_arrow_completion_spec.lua -- `lib.nvim.ui.kit.input` with a value list
-- as `completion`: <Down> and <Up> open the popup (the values the typed text starts first,
-- then those that contain it) and select its first or last entry; with the popup open they
-- walk it as before; with nothing to offer <Down> still goes on to the button row.
--
-- `vim.fn.complete`, `vim.fn.pumvisible` and `nvim_feedkeys` are replaced: a headless run
-- draws no popup, so the spec records what the keys ask for.

return function(H)
  local ok = H.ok
  --- `H.eq` compares by identity; two lists are compared by content.
  local function eq(actual, expected, msg)
    if type(actual) == "table" or type(expected) == "table" then
      ok(vim.deep_equal(actual, expected), (msg or "") .. ": got " .. vim.inspect(actual))
    else
      H.eq(actual, expected, msg)
    end
  end
  local kit = require("lib.nvim.ui.kit")
  local api = vim.api

  local real_complete, real_pumvisible, real_feedkeys =
    vim.fn.complete, vim.fn.pumvisible, api.nvim_feedkeys
  local shown, fed, popup_open

  vim.fn.complete = function(_, items)
    shown = items
    popup_open = true
  end
  vim.fn.pumvisible = function()
    return popup_open and 1 or 0
  end
  api.nvim_feedkeys = function(keys)
    fed[#fed + 1] = vim.fn.keytrans(keys)
  end

  local VALUES = { "Acme", "Fabrikam", "Northwind", "Safe Co", "Fable" }

  --- A prompt with `line` typed, then the insert-mode mapping of `lhs` called.
  ---@param line string
  ---@param lhs string
  ---@param extra? table  more options of the prompt
  ---@param already_open? boolean
  ---@return table surf
  local function press(line, lhs, extra, already_open)
    shown, fed, popup_open = nil, {}, already_open == true
    local surf = kit.input(vim.tbl_extend("force", {
      completion = function()
        return VALUES
      end,
    }, extra or {}))
    api.nvim_buf_set_lines(surf.bufnr, 0, -1, false, { line })
    api.nvim_win_set_cursor(surf.winid, { 1, #line })
    local map = vim.fn.maparg(lhs, "i", false, true)
    ok(map and map.callback, lhs .. " is not mapped in insert mode")
    map.callback()
    return surf
  end

  local surf = press("f", "<Down>")
  eq(
    shown,
    { "Fabrikam", "Fable", "Safe Co" },
    "<Down> lists what starts with f, then what contains it"
  )
  eq(fed, { "<C-N>" }, "<Down> selects the first entry")
  surf:close()

  surf = press("", "<Down>")
  eq(#shown, #VALUES, "<Down> on an empty field offers every value")
  surf:close()

  surf = press("f", "<Up>")
  eq(fed, { "<C-P>" }, "<Up> selects the last entry")
  surf:close()

  surf = press("f", "<Down>", nil, true)
  eq(shown, nil, "<Down> with the popup open does not open it again")
  eq(fed, { "<Down>" }, "<Down> with the popup open walks it")
  surf:close()

  surf = press("zzz", "<Down>")
  eq(shown, nil, "<Down> with no candidate opens nothing")
  eq(fed, {}, "<Down> with no candidate feeds no key")
  surf:close()

  surf = press("f", "<Down>", { buttons = { { id = "submit", label = "OK" } } })
  eq(shown ~= nil, true, "<Down> in a prompt with buttons opens the list first")
  eq(fed, { "<C-N>" }, "<Down> in a prompt with buttons selects the first entry")
  surf:close()

  surf = press("zzz", "<Down>", { buttons = { { id = "submit", label = "OK" } } })
  eq(shown, nil, "no candidate: no popup")
  eq(fed, {}, "no candidate: the key moved the focus to the buttons, it fed nothing")
  eq(vim.bo[surf.bufnr].modifiable, false, "the buffer is locked: the focus is on the buttons")
  surf:close()

  vim.fn.complete, vim.fn.pumvisible, api.nvim_feedkeys =
    real_complete, real_pumvisible, real_feedkeys
end
