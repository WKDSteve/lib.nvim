-- TESTS/pick_engine_spec.lua -- `engine` of lib.nvim.pick (`list`, `select`, `serves`): who answers, what "not served"
-- means, and that a call without it stays as it was. The adapters on the real engines: pick_engine_real_*_spec.lua.

---@diagnostic disable: need-check-nil, missing-fields

return function(H)
  local ok = H.ok
  ---H.eq, for tables by what is in them.
  local function eq(got, want, msg)
    if type(want) == "table" then
      got, want = vim.inspect(got), vim.inspect(want)
    end
    H.eq(got, want, msg)
  end
  local pick = require("lib.nvim.pick")

  local function has(text, part, msg)
    ok(type(text) == "string" and text:find(part, 1, true), (msg or part) .. ": " .. tostring(text))
  end
  local function wins()
    return #vim.api.nvim_list_wins()
  end
  local log
  local function ends(more)
    log = {}
    return vim.tbl_extend("force", {
      items = { "a", "b" },
      on_select = function(item)
        log[#log + 1] = "select " .. tostring(item)
      end,
      on_cancel = function()
        log[#log + 1] = "cancel"
      end,
    }, more)
  end
  local function choice(item, idx)
    log[#log + 1] = ("choice %s %s"):format(item, idx)
  end
  ---Nothing opened and nothing is called, also later.
  local function quiet(before, msg)
    vim.wait(50)
    eq(log, {}, msg .. ": no callback")
    eq(wins(), before, msg .. ": no window")
  end
  local before = wins()

  -- ── nobody there ────────────────────────────────────────────────────────────
  do
    local handle, why = pick.list(ends({ engine = "nope" }))
    eq(handle, nil, "an unknown name is not served")
    eq(why, "nope: unknown engine")
    quiet(before, "unknown")
    handle, why = pick.list(ends({ engine = { "nope", "native", "ui_select" } }))
    eq(handle, nil)
    has(why, "nope: unknown engine; native: only a pickers.nvim", "the reason names all")
    has(why, "; ui_select: vim.ui.select has no list", "the reason names all")
    quiet(before, "an order")
    local opened
    log = {}
    opened, why = pick.select({ "a" }, { engine = { "nope", "native" } }, choice)
    eq(opened, false, "select says false")
    has(why, "nope: unknown engine; native: ", "and why")
    quiet(before, "select")
    for _, engine in ipairs({ {}, 5, { 5 } }) do
      handle, why = pick.list(ends({ engine = engine }))
      eq({ handle, why }, { nil, "no engine is named" }, "a wrong value is not served")
    end
    eq({ pick.serves("nope") }, { false, "nope: unknown engine" })
    eq({ pick.serves({ "nope", "kit" }) }, { true }, "one of an order is enough")
    eq({ pick.serves("ui_select", "select") }, { true })
    eq(pick.serves("ui_select"), false, "the default is list")
    eq(pick.serves("kit", "files"), false, "only list and select")
  end

  -- an engine that is not installed, and one that does not load
  do
    local function without(searcher, fn)
      table.insert(package.loaders, 2, searcher)
      local kept = {}
      for name in pairs(package.loaded) do
        if name:match("^telescope") then
          kept[name], package.loaded[name] = package.loaded[name], nil
        end
      end
      local fine, err = pcall(fn)
      table.remove(package.loaders, 2)
      for name, mod in pairs(kept) do
        package.loaded[name] = mod
      end
      if not fine then
        error(err, 0)
      end
    end
    without(function(name)
      return name == "telescope.pickers"
          and function()
            error("module 'telescope.pickers' not found: stand-in", 0)
          end
        or nil
    end, function()
      has(select(2, pick.serves("telescope")), "telescope.nvim is not installed")
      local handle = pick.list(ends({ engine = "telescope" }))
      eq(handle, nil)
      quiet(before, "not installed")
    end)
    without(function(name)
      return name == "telescope.pickers"
          and function()
            error("broken file\nsecond line", 0)
          end
        or nil
    end, function()
      eq(
        select(2, pick.serves("telescope")),
        "telescope: telescope.nvim does not load (broken file)"
      )
    end)
  end

  -- what an adapter reports: a stand-in for the one of telescope
  do
    local adapter, call = "lib.nvim.pick.engines.telescope", nil
    local kept = package.loaded[adapter]
    package.loaded[adapter] = {
      open = function(c)
        call = c
        return { close = function() end }
      end,
    }
    local engines = require("lib.nvim.pick.engines")
    local fine, err = pcall(H.with_patched, engines, "missing", function() end, function()
      local sels = {}
      local opts = ends({
        engine = "telescope",
        items = { "a", "b", "c" },
        actions = {
          go = {
            key = "<M-g>",
            fn = function(sel)
              sels[#sels + 1] = sel
            end,
          },
        },
      })
      pick.list(opts)
      call.choose(nil, {})
      call.choose(2, { 3, 1 }, call.keys[1].run)
      call.choose(2, { 3, 1 }, call.keys[1].run)
      call.closed()
      vim.wait(50)
      eq(#sels, 1, "one end, also for an action")
      eq(sels[1].marked, { "a", "c" }, "marks in the order of the list")
      eq({ sels[1].current, #sels[1].items }, { "b", 2 })
      eq(log, {}, "an action is not a dismissal")
      log = {}
      pick.select({ "x" }, { engine = "telescope" }, choice)
      eq(call.marks, false, "select has one answer")
      call = nil
      eq(pick.select({}, { engine = "telescope" }, choice), true)
      vim.wait(50)
      eq(call, nil, "select without rows opens nothing")
      eq(log, { "choice nil nil" })
    end)
    package.loaded[adapter] = kept
    assert(fine, err)
  end

  -- fzf-lua without the program, and a call of it that is over at once (it reports its errors itself)
  do
    local loaded =
      { ["fzf-lua"] = {}, ["fzf-lua.config"] = { globals = { fzf_bin = "no-such-fzf" } } }
    loaded["fzf-lua"].fzf_exec = function()
      local co = coroutine.create(function() end)
      coroutine.resume(co)
      return co
    end
    local kept = {}
    for name, mod in pairs(loaded) do
      kept[name], package.loaded[name] = package.loaded[name] or false, mod
    end
    local there = 0
    local fine, err = pcall(H.with_patched, vim.fn, "executable", function()
      return there
    end, function()
      eq(select(2, pick.serves("fzf-lua")), "fzf-lua: the program fzf is not installed")
      there = 1
      eq({ pick.serves("fzf-lua") }, { true })
      local handle, why = pick.list(ends({ engine = { "fzf-lua", "kit" } }))
      eq(handle, nil)
      eq(why, "fzf-lua: failed to open (fzf-lua opened nothing)")
      quiet(before, "a call of fzf-lua that is over")

      local actions
      loaded["fzf-lua"].fzf_exec = function(_, o)
        actions = o.actions
        return coroutine.create(function() end)
      end
      local sel
      pick.list(ends({
        engine = "fzf-lua",
        on_select = function(_, s)
          sel = s
        end,
      }))
      actions.default({ "b\t2", "a\t1" })
      vim.wait(50)
      eq({ sel.current, sel.items }, { "a", { "a", "b" } }, "marked in another order")
    end)
    for name in pairs(loaded) do
      package.loaded[name] = kept[name] or nil
    end
    assert(fine, err)
  end

  -- ── what the small adapters do not have ─────────────────────────────────────
  H.with_patched(require("lib.nvim.pick.engines"), "missing", function()
    return nil
  end, function()
    H.with_patched(require("lib.nvim.pick.engines"), "own_list", function()
      error("must not be opened")
    end, function()
      for part, more in pairs({
        ["a preview needs pickers.nvim"] = { preview = function() end },
        ["items from a producer needs pickers.nvim"] = { items = function() end },
        ["rows that cannot be chosen needs pickers.nvim"] = { selectable = function() end },
        ["rows marked from the start needs pickers.nvim"] = { marked_keys = { 1 } },
        ["an action that keeps the list open needs pickers.nvim"] = {
          actions = { a = { key = "<M-a>", close = false, fn = function() end } },
        },
        ["d is no key"] = { actions = { a = { key = "d", fn = function() end } } },
      }) do
        local handle, why = pick.list(ends(vim.tbl_extend("force", { engine = "snacks" }, more)))
        eq(handle, nil, part)
        has(why, part)
        quiet(before, part)
      end
    end)
  end)

  -- ── kit and ui_select ───────────────────────────────────────────────────────
  do
    local seen
    H.with_patched(require("lib.nvim.ui.kit.select"), "open", function(o)
      seen = o
      o.on_select("b", 2)
      return {}
    end, function()
      log = {}
      local opts = { engine = "kit", relative = "editor", respect_override = true }
      eq({ pick.select({ "a", "b" }, opts, choice) }, { true })
      eq({ seen.relative, seen.respect_override }, { "editor", true }, "passed on to the kit")
      eq(log, { "choice b 2" }, "an answer that comes while it opens is not lost")
      pick.select({ "a" }, { relative = "win", respect_override = true }, function() end)
      eq({ seen.relative, seen.respect_override }, { "win", true }, "also without an engine")
    end)
    H.with_patched(require("lib.nvim.ui.kit.select"), "open", function(o)
      o.on_cancel()
    end, function()
      log = {}
      local opened, why = pick.select({ "a" }, { engine = "kit" }, choice)
      eq({ opened, why }, { false, "kit: the chooser did not open" })
      quiet(before, "a kit that did not open")
    end)
    H.with_patched(require("lib.nvim.ui.kit.select"), "open", function()
      error("broken kit", 0)
    end, function()
      log = {}
      local opened, why = pick.select({ "a" }, { engine = "kit" }, choice)
      eq({ opened, why }, { false, "kit: failed to open (broken kit)" })
      quiet(before, "a kit that fails")
    end)
    H.with_patched(vim.ui, "select", function(items, o, cb)
      seen = o
      cb(items[1], 1)
      cb(nil, nil)
    end, function()
      log = {}
      eq({ pick.select({ "a" }, { engine = "ui_select", prompt = "P" }, choice) }, { true })
      eq(seen.prompt, "P")
      eq(log, { "choice a 1" }, "vim.ui.select is asked, one end")
    end)
    H.with_patched(vim.ui, "select", function(_, _, cb)
      cb(nil, nil)
      error("broken select\ntrace")
    end, function()
      log = {}
      local opened, why = pick.select({ "a" }, { engine = { "ui_select", "kit" } }, choice)
      eq(opened, false, "an engine that fails is the end of the order")
      has(why, "ui_select: failed to open (")
      has(why, "broken select)", "the first line of the error")
      quiet(before, "a select that fails")
    end)
    log = {}
    eq(pick.select({}, { engine = "kit" }, choice), true, "an empty list")
    eq(log, {}, "never inside the call")
    vim.wait(50)
    eq(log, { "choice nil nil" }, "is one dismissal")

    local handle = pick.list(ends({ engine = "kit" }))
    ok(handle and handle.set_items, "the list of the kit")
    handle.close()
    quiet(before, "closed")
  end

  -- ── a provider ──────────────────────────────────────────────────────────────
  do
    local got = {}
    local provider = {
      list = function(o)
        got[#got + 1] = o
        return { close = function() end, set_items = function() end }
      end,
      select = function(_, o)
        got[#got + 1] = o
      end,
    }
    -- an old one, without `serves`: it never gets a call that names an engine
    local off = pick.register("old", provider)
    eq(pick.serves("kit"), true, "an old provider: lib.nvim answers itself")
    pick.list(ends({ engine = "kit" })).close()
    has(select(2, pick.list(ends({ engine = "native" }))), "native: only a pickers.nvim")
    eq(#got, 0, "an old provider would answer with an engine of its choice")
    pick.list(ends({}))
    pick.select({ "a" }, {}, choice)
    eq(#got, 2, "and has the calls without one, as before")
    off()

    got = {}
    local asked = {}
    provider.serves = function(name, op)
      asked[#asked + 1] = name .. " " .. op
      if name == "snacks" then
        return false, "no snacks"
      elseif name == "broken" then
        error("cannot say", 0)
      elseif name == "native" or name == "telescope" then
        return true
      end
    end
    off = pick.register("new", provider)
    ok(pick.list(ends({ engine = { "snacks", "native", "telescope" } })), "the first that is there")
    eq(#got, 1)
    eq(got[1].engine, "native", "the provider gets one name")
    eq(asked, { "snacks list", "native list" })
    pick.select({ "a" }, { engine = "telescope" }, choice)
    eq(got[2].engine, "telescope")
    eq({ pick.serves("snacks") }, { false, "snacks: no snacks" }, "its no is final")
    eq({ pick.serves("broken") }, { false, "broken: cannot say" })
    eq(pick.serves("kit"), true, "what it does not know lib.nvim answers")

    provider.list = function()
      return nil, "not now"
    end
    provider.select = function()
      return false, "not now"
    end
    eq({ pick.list(ends({ engine = "native" })) }, { nil, "native: not now" })
    log = {}
    eq({ pick.select({ "a" }, { engine = "native" }, choice) }, { false, "native: not now" })
    quiet(before, "a provider that did not open")

    -- fails with a window open and an end told: the window goes, the end does not count, now or later
    local late
    provider.list = function(o)
      vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
        relative = "editor",
        row = 1,
        col = 1,
        width = 5,
        height = 1,
      })
      o.on_cancel()
      late = o
      error("half open", 0)
    end
    local handle, why = pick.list(ends({ engine = { "native", "kit" } }))
    eq(handle, nil)
    eq(why, "native: failed to open (half open)", "no other engine takes over")
    late.on_select("a", {})
    late.on_cancel()
    quiet(before, "a half opened list")

    -- one end, whatever the engine tells
    provider.list = function(o)
      late = o
      return { close = function() end }
    end
    pick.list(ends({ engine = "native" }))
    late.on_select("a", {})
    late.on_cancel()
    eq(log, { "select a" }, "one end")

    -- without an engine a provider that fails is still replaced by the kit
    provider.select = function()
      error("x")
    end
    local kit = 0
    H.with_patched(require("lib.nvim.ui.kit.select"), "open", function()
      kit = kit + 1
      return {}
    end, function()
      H.with_patched(vim, "notify", function() end, function()
        eq(pick.select({ "a" }, {}, choice), true)
        vim.wait(20)
      end)
    end)
    eq(kit, 1, "without an engine the kit takes over, as before")
    off()
  end

  -- without `engine` the module that serves it is not even loaded, and a reopened list has its first query
  do
    package.loaded["lib.nvim.pick.engines"] = nil
    local got = {}
    local off = pick.register("p", {
      list = function(o)
        got[#got + 1] = o
        return {
          close = function() end,
          query = function()
            return "typed"
          end,
        }
      end,
    })
    pick.list(ends({ query = "first" })).set_items({ "c" })
    eq({ got[1].query, got[2].query }, { "first", "first" })
    eq(package.loaded["lib.nvim.pick.engines"], nil)
    off()
  end

  -- ── the end of a list in a terminal ─────────────────────────────────────────
  do
    local closing = require("lib.nvim.pick.engines.closing")
    local get_mode, told = vim.api.nvim_get_mode, 0
    local function tell()
      told = told + 1
    end
    closing.after_terminal(tell)
    eq(told, 1, "no terminal mode: at once")
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.api.nvim_get_mode = function()
      return { mode = "t", blocking = false }
    end
    closing.after_terminal(tell)
    eq(told, 1, "the mode of a closed list: not yet")
    vim.api.nvim_exec_autocmds("ModeChanged", { pattern = "t:n" })
    vim.wait(200, function()
      return told == 2
    end)
    eq(told, 2, "once it is over")
    closing.after_terminal(tell)
    vim.wait(2000, function()
      return told == 3
    end)
    vim.wait(600)
    eq(told, 3, "a mode that stays: told all the same, and each only once")
    -- a list that was opened from a terminal of the user: that mode is the user's
    local own, buf = vim.api.nvim_get_current_buf(), vim.api.nvim_create_buf(false, true)
    vim.api.nvim_open_term(buf, {})
    vim.api.nvim_win_set_buf(0, buf)
    closing.after_terminal(tell)
    vim.api.nvim_get_mode = get_mode
    vim.api.nvim_win_set_buf(0, own)
    vim.api.nvim_buf_delete(buf, { force = true })
    eq(told, 4, "in a terminal of the user: at once")
  end

  -- ── a second answer to a call that is over ──────────────────────────────────
  do
    vim.wait(20) -- what the parts above have said on purpose is out by then
    local notify, notes = vim.notify, {}
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.notify = function(text)
      notes[#notes + 1] = text
    end
    ---@param want integer
    local function said(want, msg)
      vim.wait(50, function()
        return #notes > want
      end)
      eq(#notes, want, msg .. ": " .. vim.inspect(notes))
      ok(want == 0 or notes[1]:find("answered already", 1, true), tostring(notes[1]))
      notes = {}
    end
    local got ---@type table
    local function keep(o)
      got = o
    end
    local off = pick.register("spec", {
      select = function(_, _, on_choice)
        got = { on_choice = on_choice }
      end,
      list = function(o)
        got = o
        return { close = function() end }
      end,
      files = keep,
      grep = keep,
      smart = keep,
      builtin = function(_, o)
        got = o
      end,
    })

    log = {}
    pick.select({ "a", "b" }, {}, function(item)
      log[#log + 1] = tostring(item)
    end)
    got.on_choice("a", 1)
    got.on_choice(nil, nil)
    said(0, "select: a dismissal after the choice")
    got.on_choice("b", 2)
    said(1, "select: a second choice")
    eq(log, { "a" })
    ---@diagnostic disable-next-line: param-type-mismatch
    pick.select({ "a", "b" }, {}, nil)
    eq({ pcall(got.on_choice, nil, nil) }, { true }, "select: dismissed without an on_choice")
    ---@diagnostic disable-next-line: param-type-mismatch
    pick.select({ "a", "b" }, {}, nil)
    eq({ pcall(got.on_choice, "a", 1) }, { true }, "select: answered without an on_choice")

    for _, op in ipairs({ "files", "grep", "smart", "list", "builtin" }) do
      local open = op == "builtin"
          and function(o)
            o.on_confirm = o.on_select
            pick.builtin("x", o)
          end
        or pick[op]
      local answer = op == "builtin" and "on_confirm" or "on_select"
      open(ends({}))
      got[answer]("a", { items = { "a" } })
      got.on_cancel()
      said(0, op .. ": one answer, and the end of its window")
      got[answer]("b", { items = { "b" } })
      said(1, op .. ": a second answer")
      eq(#log, 1, op .. ": one end")
      open(ends({}))
      got.on_cancel()
      got.on_cancel()
      said(0, op .. ": dismissed")
      got[answer]("a", { items = { "a" } })
      said(1, op .. ": an answer after the dismissal")
      eq(#log, 1, op .. ": one end")
    end

    -- the caller ended or replaced it: no second answer
    local handle = pick.list(ends({}))
    local first = got
    handle.set_items({ "c" })
    first.on_cancel()
    first.on_select("a", { items = { "a" } })
    said(0, "list: the one that set_items replaced")
    handle.close()
    got.on_cancel()
    got.on_select("c", { items = { "c" } })
    said(0, "list: closed by the caller")
    eq(log, {})
    off()
    vim.notify = notify
  end

  -- ── the fake, and health ────────────────────────────────────────────────────
  do
    local fake = pick.testing.fake()
    fake:engines({ telescope = "not here", snacks = false })
    eq({ pick.serves({ "telescope", "snacks" }) }, {
      false,
      "telescope: not here; snacks: not installed",
    })
    eq(pick.list(ends({ engine = "telescope" })), nil)
    eq(#fake.calls, 0, "not served, not called")
    ok(pick.list(ends({ engine = { "telescope", "fzf-lua" } })))
    eq(fake.calls[1].opts.engine, "fzf-lua", "the engine that would have opened")
    fake:pick("b")
    eq(log, { "select b" })
    local lines = {}
    local function line(text)
      lines[#lines + 1] = text
    end
    pick.health({ start = line, ok = line, info = line, warn = line }, "x", { "telescope", "kit" })
    local text = table.concat(lines, "\n")
    has(text, "engine `telescope` cannot be used: telescope: not here")
    has(text, "engine `kit` can be used")
    fake:restore()
  end
end
