-- TESTS/pick_move_spec.lua -- `on_move` of lib.nvim.pick.list: when the caller is told the item under the cursor. The
-- engines themselves are in support/pick_engine_real.lua.

return function(H)
  local eq, ok = H.eq, H.ok
  local pick = require("lib.nvim.pick")

  local function keys(k)
    vim.api.nvim_feedkeys(vim.keycode(k), "x", false)
    vim.wait(60)
  end

  -- ── the kit, in an editor without room for a preview ─────────────────────
  local log = {}
  local function open(more)
    log = {}
    return pick.list(vim.tbl_extend("force", {
      items = { "one", "two", "three" },
      on_move = function(item)
        log[#log + 1] = item
      end,
      on_select = function(item)
        log[#log + 1] = "select " .. item
      end,
      on_cancel = function()
        log[#log + 1] = "cancel"
      end,
    }, more or {}))
  end
  local function said()
    vim.wait(60)
    return table.concat(log, " ")
  end

  local h = open()
  eq(said(), "one", "kit: the row the list opens on, once")
  h.refresh()
  eq(said(), "one", "kit: a redraw is no move")
  keys("<Down>")
  eq(said(), "one two", "kit: a key")
  h.set_items({ "zero", "two" })
  eq(said(), "one two", "kit: new rows, the same item under the cursor")
  h.set_items({ "zero" })
  eq(said(), "one two zero", "kit: another one, without a key")
  h.set_items({})
  eq(said(), "one two zero", "kit: no row, nothing to tell")
  h.close()
  eq(said(), "one two zero", "kit: close() tells nothing")

  h = open({ cursor_key = "three" })
  eq(said(), "three", "kit: opens on the row of cursor_key")
  h.close()

  open()
  keys("<Down>")
  keys("<CR>")
  eq(said(), "one two select two", "kit: the choice comes last")

  open({ marks = false, on_move = false })
  eq(said(), "", "no function, no move")
  keys("<Esc>")
  keys("<Esc>")

  local warned
  local notify = vim.notify
  vim.notify = function(m)
    warned = m
  end
  h = open({
    on_move = function()
      error("broken caller")
    end,
  })
  vim.wait(60)
  vim.notify = notify
  ok(h and not h.is_closed(), "a caller that raises does not take the list down")
  ok(warned and warned:find("broken caller", 1, true), "and hears of it")
  h.close()

  -- ── a provider: it may report as often and as late as it likes ───────────
  eq(pick.available("on_move"), true, "the kit knows it")
  local listed
  local provider = {
    list = function(opts)
      listed = opts
      opts.on_move("early") -- before anybody has the handle
      eq(#log, 0, "not told while the list opens")
      return { set_items = function() end, close = function() end }
    end,
  }
  pick.register("spec-move", provider)
  eq(pick.available("on_move"), false, "a provider that has never heard of it")
  provider.on_move = true
  eq(pick.available("on_move"), true, "one that has")

  open({
    key = function(item)
      return item:lower()
    end,
  })
  eq(said(), "early", "told when the list is there")
  listed.on_move("a")
  listed.on_move("A")
  listed.on_move(nil)
  listed.on_move("b")
  listed.on_move("a")
  eq(said(), "early a b a", "once per row, by its key")
  listed.on_select("a")
  listed.on_move("b")
  eq(said(), "early a b a select a", "nothing after a choice")

  open()
  listed.on_cancel()
  listed.on_move("b")
  eq(said(), "early cancel", "nothing after a dismissal")

  h = open()
  h.close()
  listed.on_move("b")
  eq(said(), "early", "nothing after close()")

  open({
    actions = {
      go = { key = "<M-g>", fn = function() end },
      stay = { key = "<M-s>", close = false, fn = function() end },
    },
  })
  listed.actions.stay.fn({}, {})
  listed.on_move("b")
  eq(said(), "early b", "an action that keeps the list open is no end")
  listed.actions.go.fn({}, {})
  listed.on_move("c")
  eq(said(), "early b", "one that closes it is")

  open({
    location = function()
      return nil
    end,
  })
  listed.on_select("early")
  listed.on_move("b")
  eq(said(), "early select early", "over")
  local round = listed.resumed()
  listed.on_move("early")
  eq(said(), "early select early early", "brought back by the engine: from the start")
  round.on_cancel()
  listed.on_move("b")
  eq(said(), "early select early early cancel", "and over again")

  provider.list = function(opts)
    opts.on_move("a")
    return nil, "no list"
  end
  provider.serves = function()
    return true
  end
  log = {}
  local none = pick.list({
    engine = "telescope",
    items = { "a" },
    on_move = function(item)
      log[#log + 1] = item
    end,
  })
  eq(none, nil, "nothing opened")
  eq(said(), "", "so nothing was told")
  pick.unregister("spec-move")

  -- ── fzf-lua: its event `focus`, without the program ──────────────────────
  local config = package.loaded["fzf-lua.config"]
  package.loaded["fzf-lua.config"] = { globals = {} }
  local follow = require("lib.nvim.pick.engines.fzf_lua").on_move
  local function lines_of(start, ...)
    local actions, told = {}, {}
    follow(actions, function(line)
      told[#told + 1] = line
    end, start)
    for _, line in ipairs({ ... }) do
      actions.focus.fn({ line })
    end
    return table.concat(told, " ")
  end
  eq(lines_of(nil, "a", "b", ""), "a b", "fzf: every line, but no empty one")
  eq(
    lines_of("b", "a", "b", "a"),
    "b a",
    "fzf: the first row on the way to the asked one is left out"
  )
  eq(lines_of("b", "b", "a"), "b a", "fzf: also when it was not told at all")
  package.loaded["fzf-lua.config"] = { globals = { fzf_bin = "/usr/bin/sk" } }
  local actions = {}
  follow(actions, function() end)
  eq(next(actions), nil, "skim has no such event and gets no key it does not know")
  package.loaded["fzf-lua.config"] = config

  local fake = pick.testing.fake()
  open()
  fake:move("two")
  fake:pick("two")
  eq(said(), "two select two", "the fake moves its cursor")
  fake:restore()
end
