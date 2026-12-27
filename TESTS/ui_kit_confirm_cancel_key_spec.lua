-- Test code: when something here comes back nil, this file must crash and
-- name it rather than silently skip -- see TESTS/ui_kit_spec.lua's header.
---@diagnostic disable: need-check-nil
-- TESTS/ui_kit_confirm_cancel_key_spec.lua -- when the way out (Cancel, Abbrechen, ...) shares its
-- first letter with another button of a lib.nvim.ui.kit.confirm dialog, the letter is the way out's:
-- `{ "Create", "Cancel" }` once made `c` create the file. The marked letter is always the key, and
-- the answer (label and position) is that of the button.

return function(H)
  local restores = {}
  local ok_body, err_body = pcall(function()
    local confirm = require("lib.nvim.ui.kit.confirm")
    local dialog = require("lib.nvim.ui.dialog")
    local api = vim.api

    local function eq(actual, expected, msg)
      H.ok(
        vim.deep_equal(actual, expected),
        ("%s: expected %s, got %s"):format(msg, vim.inspect(expected), vim.inspect(actual))
      )
    end

    confirm.close()
    local warnings = {}
    restores[#restores + 1] = { vim, "notify", vim.notify }
    vim.notify = function(msg)
      warnings[#warnings + 1] = msg
    end

    local function open(opts)
      local calls = {}
      opts.question = opts.question or "Q?"
      opts.on_answer = function(v, i)
        calls[#calls + 1] = v == nil and "nil" or { v, i }
      end
      local surf = confirm.open(opts)
      H.ok(surf, "the dialog opened")
      return calls, surf
    end

    local function type_keys(keys)
      api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "x", false)
    end

    --- The underlined letter of each button, "" where a button shows none.
    local function marked(surf)
      local out = {}
      local ranges = confirm.button_ranges()
      for i, r in ipairs(ranges) do
        out[i] = ""
        for _, m in ipairs(api.nvim_buf_get_extmarks(surf.bufnr, -1, 0, -1, { details = true })) do
          if
            m[4].hl_group == "KitHotkey"
            and m[2] == r.row
            and m[3] >= r.start_col
            and m[3] < r.end_col
          then
            out[i] = api.nvim_buf_get_text(surf.bufnr, m[2], m[3], m[2], m[4].end_col, {})[1]
          end
        end
      end
      return out
    end

    --- The dialog of `opts` marks `letters`, and each of them (and its capital) picks its button
    --- with the label and the position the caller gave it.
    local function check(name, opts, labels, letters)
      local _, surf = open(vim.tbl_extend("force", {}, opts))
      eq(marked(surf), letters, name .. ": the marked letters")
      confirm.cancel()
      for i, letter in ipairs(letters) do
        if letter ~= "" then
          for _, key in ipairs({ vim.fn.tolower(letter), vim.fn.toupper(letter) }) do
            local calls = open(vim.tbl_extend("force", {}, opts))
            type_keys(key)
            eq(calls, { { labels[i], i } }, ("%s: %s picks button %d"):format(name, key, i))
            confirm.close()
          end
        end
      end
    end

    local function list(name, choices, letters, extra)
      check(name, vim.tbl_extend("force", { choices = choices }, extra or {}), choices, letters)
    end

    list("Create/Cancel", { "Create", "Cancel" }, { "r", "C" })
    -- the default does not make the button that does something the owner of the letter
    list("Create/Cancel, default 1", { "Create", "Cancel" }, { "r", "C" }, { default = 1 })
    list("Close/Cancel", { "Close", "Cancel" }, { "o", "C" })
    list("three buttons", { "Create", "Copy", "Cancel" }, { "r", "o", "C" })
    list("as create_on_missing", { "Create", "Open in filetree", "Cancel" }, { "r", "O", "C" })
    list("German", { "Anlegen", "Abbrechen" }, { "n", "A" })
    -- "Keep" and "Abort" are no words for a way out: they may well do something
    list("Keep is the named default", { "Kill", "Keep" }, { "i", "K" }, { default = "Keep" })
    list("Keep without a default", { "Kill", "Keep" }, { "K", "e" })
    list("Abort beside Cancel", { "Continue", "Abort", "Cancel" }, { "o", "A", "C" })
    list("a longer way out", { "Change", "Cancel all" }, { "a", "C" })
    list("Nope is no way out", { "Nuke", "Nope" }, { "N", "o" })
    list("No before Next", { "Next", "No" }, { "e", "N" })
    -- umlauts: nothing is a way out, the named default takes the shared letter, in either case
    list("umlaut default", { "Überschreiben", "Überspringen" }, { "b", "Ü" }, { default = 2 })
    list("umlaut default by label", { "Öffnen", "Ölen" }, { "f", "Ö" }, { default = "Ölen" })
    list("umlaut, no default", { "Öffnen", "Ölen" }, { "Ö", "e" })
    list("umlaut beside a way out", { "Ändern", "Abbrechen" }, { "Ä", "A" })
    -- no free letter left: a digit, and no mark that lies about a key
    list("no free letter", { "C", "Cancel" }, { "", "C" })
    local calls = open({ choices = { "C", "Cancel" } })
    type_keys("1")
    eq(calls, { { "C", 1 } }, "the button without a letter has its digit")

    -- `&` marks: kept, unless they take the letter of the way out
    local function marks(name, choices, labels, letters)
      warnings = {}
      check(name, { choices = choices }, labels, letters)
    end
    marks("& kept", "Cre&ate\nCancel", { "Create", "Cancel" }, { "a", "C" })
    eq(warnings, {}, "nothing to report")
    marks("& on the way out", "Create\n&Cancel", { "Create", "Cancel" }, { "r", "C" })
    eq(warnings, {}, "nothing to report")
    marks("& against cancel", "&Create\nCancel", { "Create", "Cancel" }, { "r", "C" })
    eq(warnings, {}, "nothing the user could mend")
    marks("& of the way out elsewhere", "Create\nCa&ncel", { "Create", "Cancel" }, { "r", "n" })
    check(
      "& of the way out elsewhere, default",
      { choices = "Create\nCa&ncel", default = 1 },
      { "Create", "Cancel" },
      { "r", "n" }
    )
    for _, choices in ipairs({ "Create\nCa&ncel", "&Create\nCa&ncel" }) do
      local c = open({ choices = choices })
      type_keys("c")
      eq(c, {}, "c picks nothing: it is not the key of the button that creates")
      confirm.cancel()
    end
    -- as filetree marks its buttons: an & on both, the way out's on another letter
    marks(
      "marked by a plugin",
      "D&elete all\n&Confirm each\nC&ancel",
      { "Delete all", "Confirm each", "Cancel" },
      { "e", "o", "a" }
    )

    -- the same through kit.ask, after its grace period
    local grace = confirm.ASK_HOTKEY_GRACE_MS
    confirm.ASK_HOTKEY_GRACE_MS = 0
    restores[#restores + 1] = { confirm, "ASK_HOTKEY_GRACE_MS", grace }
    local asked = {}
    confirm.ask({
      question = "Q?",
      choices = { "Create", "Cancel" },
      on_answer = function(v, i)
        asked[#asked + 1] = { v, i }
      end,
    })
    type_keys("c")
    eq(asked, { { "Cancel", 2 } }, "ask: c cancels")

    -- dialog.choose answers the position of the button, as before
    local chosen = {}
    dialog.choose("Q?", "Create\nCancel", 1, function(i)
      chosen[#chosen + 1] = i
    end)
    type_keys("c")
    eq(chosen, { 2 }, "choose: c is the second button")
  end)
  for i = #restores, 1, -1 do
    local r = restores[i]
    r[1][r[2]] = r[3]
  end
  require("lib.nvim.ui.kit.confirm").close()
  if not ok_body then
    error(err_body, 0)
  end
end
