-- TESTS/ui_kit_select_answer_spec.lua -- lib.nvim.ui.kit.select: every list gives exactly one answer.
--
-- A pick is delivered after Neovim reported the way back into the window under the list (see
-- ui_kit_menu_action_spec.lua), so something can happen in between. A menu drops its action then; a list does not, code
-- may wait for the answer (`kit.async`).

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  dofile(dir .. "/typed_child.lua").with(function(child)
    child.lua([[
      vim.o.messagesopt = "wait:0,history:500" -- an error must not wait for <CR>
      vim.o.hidden = true
      vim.cmd("runtime! plugin/matchparen.vim") -- as in a normal start; without a listener there is no report
      local function say(what)
        return function(item, idx)
          got[#got + 1] = what .. (idx and ":" .. vim.inspect(item):gsub("%s", "") .. vim.inspect(idx):gsub("%s", "") or "")
        end
      end
      open = {
        list = function() return kit.select({ items = { "a", "b" }, on_select = say("pick"), on_cancel = say("cancel") }) end,
        multi = function()
          return kit.select({ items = { "a", "b" }, multi = true, on_select = say("pick"), on_cancel = say("cancel") })
        end,
        ui = function()
          return kit.prompt({ question = "Q", default = "No", on_answer = function(a) got[#got + 1] = tostring(a) end })
        end,
        async = function()
          thread = kit.async.run(function()
            say("woke")(kit.async.select({ items = { "a", "b" } }))
          end)
        end,
      }
      -- What happens on the report, before the answer is due.
      disturb = {
        nothing = function() end,
        ["another window"] = function() vim.cmd.new() end,
        ["another buffer"] = function() vim.cmd.enew() end,
        ["the window closed"] = function() vim.api.nvim_win_close(origin, true) end,
        ["the buffer deleted"] = function() vim.api.nvim_buf_delete(vim.api.nvim_win_get_buf(origin), { force = true }) end,
        ["the typeahead emptied"] = function() error("x") end,
      }
      function start(kind, what)
        vim.cmd("silent! only! | enew! | split | enew!")
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three" })
        got, notified, happened, origin = {}, nil, false, vim.api.nvim_get_current_win()
        open[kind]()
        vim.api.nvim_create_autocmd("WinClosed", { once = true, callback = function()
          vim.api.nvim_create_autocmd("CursorMoved", { once = true, callback = function()
            happened = true
            disturb[what]()
          end })
        end })
      end]])

    ---Type `keys` into the list and give every answer that came.
    ---@param kind string
    ---@param what string
    ---@param keys string
    ---@return string
    local function answers(kind, what, keys)
      child.lua("start(...)", kind, what)
      child.type(keys)
      child.lua("idle = false; vim.defer_fn(function() idle = true end, 90)") -- longer than the timer
      child.wait("idle")
      return child.lua("return table.concat(got, ' ')")
    end

    local PICK = {
      list = { "j<CR>", 'pick:"b"2' },
      multi = { "<Tab>j<Tab><CR>", 'pick:{"a","b"}{1,2}' },
      ui = { "y", "true" },
      async = { "j<CR>", 'woke:"b"2' },
    }
    local CANCEL = { list = "cancel", multi = "cancel", ui = "false", async = "woke" }
    for kind, pick in pairs(PICK) do
      for _, what in ipairs({
        "nothing",
        "another window",
        "another buffer",
        "the window closed",
        "the buffer deleted",
        "the typeahead emptied",
      }) do
        eq(answers(kind, what, pick[1]), pick[2], ("%s, picked, %s"):format(kind, what))
        eq(child.lua("return happened"), true, "... which did happen before the answer")
        eq(child.lua("return notified"), vim.NIL, "... and nothing is reported")
        eq(answers(kind, what, "<Esc>"), CANCEL[kind], ("%s, dismissed, %s"):format(kind, what))
      end
    end
    eq(child.lua("return coroutine.status(thread)"), "dead", "no coroutine is left waiting")
    eq(child.lua("return require('lib.nvim.ui.kit.modal').busy()"), false, "nothing is held")

    -- ── a window the answer opens stands ───────────────────────────────────
    for _, kind in ipairs({ "select", "async" }) do
      child.lua(
        [[
          vim.cmd("silent! only! | enew!")
          vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three" })
          local function float()
            _, win = vim.lsp.util.open_floating_preview({ "text" }, "", { focusable = false })
          end
          if ... == "select" then
            kit.select({ items = { "a", "b" }, on_select = float })
          else
            kit.async.run(function() kit.async.select({ items = { "a", "b" } }) float() end)
          end]],
        kind
      )
      child.lua("idle = false; vim.defer_fn(function() idle = true end, 60)") -- the list has been drawn
      child.wait("idle")
      child.lua("vim.api.nvim_input('<CR>')") -- `type` asks for a key while the report is due and swallows it
      eq(child.wait("win ~= nil"), true)
      child.lua("idle = false; vim.defer_fn(function() idle = true end, 90)")
      child.wait("idle")
      eq(child.lua("return vim.api.nvim_win_is_valid(win)"), true, kind .. ": the window stands")
      child.type("j")
      eq(child.lua("return vim.api.nvim_win_is_valid(win)"), false, "... until the cursor moves")
      child.lua("win = nil")
    end

    -- ── the order of what is typed in one go ───────────────────────────────
    child.lua([[got = {}
      kit.async.run(function()
        got[1] = kit.async.select({ items = { "a", "b" } })
        got[2] = kit.async.select({ items = { "x", "y" } })
        got[3] = kit.async.input({ prompt = "N" })
      end)]])
    child.type("j<CR>j<CR>text<CR>")
    eq(child.wait("got[3]"), "text", "each key reaches the dialog it was typed for")
    eq(child.lua("return table.concat(got, ' ')"), "b y text")

    -- ── a question that waits behind the list or the menu comes after ──────
    child.lua([[
      require("lib.nvim.ui.kit.confirm").ASK_HOTKEY_GRACE_MS = 0
      function waiting(open_it)
        got, notified = {}, nil
        open_it(function() got[#got + 1] = "first, at " .. vim.api.nvim_win_get_config(0).relative end)
        kit.ask({ question = "waiting?", default = "Yes", on_answer = function() got[#got + 1] = "ask" end })
      end]])
    local OPENERS = {
      select = [[waiting(function(run) kit.select({ items = { "a" }, on_select = run }) end)]],
      menu = [[waiting(function(run) kit.menu({ items = { { name = "a", cmd = run } }, flash_ms = 20 }) end)]],
    }
    for name, opener in pairs(OPENERS) do
      child.lua(opener)
      child.type("<CR>")
      eq(child.wait("got[1]"), "first, at ", name .. ": the answer comes in the window under it")
      child.wait("require('lib.nvim.ui.kit.confirm').is_open()")
      child.type("<CR>")
      eq(child.wait("got[2]"), "ask", "... then the question is asked")
      eq(child.lua("return notified"), vim.NIL, "... and nothing is dropped")
    end
  end)

  -- ── without a main loop: the timer ───────────────────────────────────────
  local kit, answers = require("lib.nvim.ui.kit"), {}
  kit.select({
    items = { "a", "b" },
    on_select = function(item)
      answers[#answers + 1] = item
    end,
    on_cancel = function()
      answers[#answers + 1] = "cancel"
    end,
  })
  kit.chooser.submit()
  eq(#answers, 0, "never in the call of the pick")
  vim.wait(2000, function()
    return #answers > 0
  end, 5)
  vim.wait(80)
  eq(table.concat(answers, " "), "a", "the timer delivers it, once")
end
