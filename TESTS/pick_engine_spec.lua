-- TESTS/pick_engine_spec.lua -- `engine` of lib.nvim.pick (`list`, `select`, `serves`): who answers, what "not served"
-- means, and that a call without it stays as it was. The adapters on the real engines: pick_engine_real_*_spec.lua.

---@diagnostic disable: need-check-nil, missing-fields

---@param H table
---@param later fun(undo: fun())  `undo` runs at the end of the spec, also when a part of it fails.
local function parts(H, later)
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

  -- ── the open list of fzf-lua ────────────────────────────────────────────────
  do
    local utils = package.loaded["fzf-lua.utils"]
    later(function()
      package.loaded["fzf-lua.utils"] = utils
    end)
    local closed = 0
    -- a window object without `hidden`
    local list = {
      close = function()
        closed = closed + 1
      end,
    }
    package.loaded["fzf-lua.utils"] = {
      fzf_winobj = function()
        return list
      end,
    }
    local fine, err = pcall(require("lib.nvim.pick.engines.fzf_lua").close_open)
    ok(fine, "a list without `hidden` is closed: " .. tostring(err))
    eq({ closed, list.closing }, { 1, true }, "once")

    -- a list that its owner has closed, and whose `on_close` raised: fzf-lua stops there, `closing`, and builds every
    -- further list into the window that is gone
    local known ---@type table|nil
    local ends_told = 0
    local theirs = {
      winopts = {
        on_close = function()
          ends_told = ends_told + 1
          error("theirs")
        end,
      },
      close = function(self)
        if self.closing then
          return
        end
        self.closing = true
        if self.winopts.on_close then
          self.winopts.on_close()
        end
        self.closing, known = nil, nil
      end,
    }
    known = theirs
    package.loaded["fzf-lua.utils"].fzf_winobj = function()
      return known
    end
    local on_close = theirs.winopts.on_close
    eq(pcall(theirs.close, theirs), false, "its own close raises")
    eq(known, theirs, "and it is still the open one")
    require("lib.nvim.pick.engines.fzf_lua").close_open()
    eq(known, nil, "it is forgotten before the next one opens")
    eq(ends_told, 1, "its end is not told again")
    eq(theirs.winopts.on_close, on_close, "and its options are as before")
    package.loaded["fzf-lua.utils"] = utils
  end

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
      -- a module that failed while it was loaded leaves an entry, which a later require() takes for a loop
      for name in pairs(package.loaded) do
        if name:match("^telescope") then
          package.loaded[name] = nil
        end
      end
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
    local stand_in = {
      open = function(c)
        call = c
        return { close = function() end }
      end,
    }
    local engines = require("lib.nvim.pick.engines")
    local function with_stand_in(fn)
      H.with_patched(package.loaded, adapter, stand_in, function()
        H.with_patched(engines, "missing", function() end, fn)
      end)
    end
    with_stand_in(function()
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

    -- a list from its opening to its end
    local place, closed ---@type { current?: integer, marked: integer[] }, integer
    stand_in.open = function(c)
      call, place, closed = c, { current = nil, marked = {} }, 0
      return {
        current = function()
          return place.current
        end,
        marked = function()
          return vim.list_slice(place.marked)
        end,
        query = function()
          return "typed"
        end,
        close = function()
          closed = closed + 1
          call.closed()
        end,
      }
    end
    local A = { id = "a", name = "Anna", word = "first" }
    local B = { id = "b", name = "two\nlines\tand a tab", word = "second" }
    local C = { id = "c", name = "Anna", word = "third" }
    ---@param more? table
    ---@return Lib.Pick.Handle
    local function open(more)
      log = {}
      local handle, why = pick.list(vim.tbl_extend("force", {
        engine = "telescope",
        title = "People",
        items = { A, B, C },
        key = function(i)
          return i.id
        end,
        format = function(i)
          return { { "> ", "Comment" }, { i.name } }
        end,
        text = function(i)
          return i.word
        end,
        on_select = function(item, sel)
          log[#log + 1] = { "select", item.id, #sel.marked, #sel.items }
        end,
        on_cancel = function()
          log[#log + 1] = "cancel"
        end,
      }, more or {}))
      return assert(handle, why)
    end
    local function settle()
      vim.wait(20)
    end
    with_stand_in(function()
      -- what the engine is handed
      open({ query = "an", cursor_key = "b" })
      eq({ call.title, call.query, call.cursor, call.marks }, { "People", "an", 2, true })
      eq(call.rows[1], { index = 1, shown = "> Anna", ordinal = "first" }, "shown and matched")
      eq(call.rows[2].shown, "> two lines and a tab", "a row is one line")
      open({ marks = false, cursor_key = "gone" })
      eq({ call.marks, call.cursor }, { false, nil }, "no marks, a key that is not there")
      call.choose(1, { 2, 3 })
      settle()
      eq(
        log,
        { { "select", "a", 0, 1 } },
        "marks = false: what an engine marked all the same is out"
      )
      pick.list(ends({ engine = "telescope", items = { "x", 7 }, cursor_key = 7 }))
      eq({ call.title, call.cursor }, { "Pick", 2 }, "without a title and a key")
      eq(call.rows[2], { index = 2, shown = "7", ordinal = "7" }, "without a format")
      open({ text = false })
      eq(call.rows[3].ordinal, "> Anna", "without a text what is shown is matched")

      -- the handle of an open list
      local handle = open()
      eq({ handle.current(), handle.marked(), handle.is_closed() }, { nil, {}, false })
      place.current, place.marked = 2, { 3, 1 }
      eq(handle.current(), B)
      eq(handle.marked(), { A, C }, "in the order of the list")

      -- a choice: once the engine is done, by its row and not by its text
      call.choose(3, { 3, 1 })
      eq(log, {}, "not inside the call of the engine")
      eq(
        { handle.is_closed(), handle.current(), handle.marked() },
        { true, nil, {} },
        "over at once"
      )
      call.closed()
      settle()
      eq(log, { { "select", "c", 2, 2 } }, "one end, the window that goes is none")

      -- <CR> on a list without a row under the cursor is no answer
      open()
      call.choose(nil, {})
      settle()
      eq(log, {}, "nothing to choose")
      call.closed()
      call.closed()
      settle()
      eq(log, { "cancel" }, "a dismissal, told once")
      open({ on_cancel = false }) -- a caller that does not ask for it
      call.closed()
      settle()

      -- closed by the caller
      handle = open()
      handle.close()
      handle.close()
      settle()
      eq({ closed, handle.is_closed(), log }, { 1, true, {} }, "close(): once, and silent")
      call.choose(1, {})
      settle()
      eq(log, {}, "an answer that was on its way is none")

      -- actions: in the order of their names, with a description, and a handle that has nothing left to change
      local got
      open({
        actions = {
          zip = { key = "<M-z>", desc = "Zip it", fn = function() end },
          add = {
            key = "<M-a>",
            fn = function(sel, h)
              h.set_items({ A })
              h.close()
              got = { sel.current.id, #sel.items, h.is_closed() }
            end,
          },
        },
      })
      eq({ call.keys[1].key, call.keys[1].desc }, { "<M-a>", "add" })
      eq({ call.keys[2].key, call.keys[2].desc }, { "<M-z>", "Zip it" })
      local asked = call
      call.choose(2, {}, call.keys[1].run)
      settle()
      eq(got, { "b", 1, true })
      eq(
        { call == asked, closed, log },
        { true, 0, {} },
        "nothing opened, nothing closed, no other end"
      )

      -- set_items: the list closes and opens in the same place
      handle = open()
      place.current = 2
      local old = call
      handle.set_items({ C, B })
      settle()
      ok(call ~= old, "opened again")
      eq(
        { call.title, call.query, call.cursor },
        { "People", "typed", 2 },
        "typed words and cursor stay"
      )
      eq(#call.rows, 2)
      eq({ log, handle.is_closed() }, { {}, false }, "no end")
      handle.set_items({ A, B, C }, { cursor_key = "c" })
      eq(call.cursor, 3, "a cursor that is asked for")
      old.choose(1, {})
      settle()
      eq(log, {}, "the list that was replaced answers no more")
      call.choose(1, {})
      settle()
      eq(log, { { "select", "a", 0, 1 } })
      old = call
      handle.set_items({ B })
      ok(call == old, "over: nothing opens")

      -- it does not open again: dismissed, and said why
      handle = open()
      local opens, said = stand_in.open, {}
      H.with_patched(vim, "notify", function(text)
        said[#said + 1] = text
      end, function()
        H.with_patched(stand_in, "open", function()
          error("broken\ntrace", 0)
        end, function()
          handle.set_items({ A })
        end)
        settle()
      end)
      eq(stand_in.open, opens)
      eq(log, { "cancel" }, "not opened again: one end")
      eq(#said, 1)
      has(said[1], "telescope did not open the list again (broken")

      -- select: the item and its index, also for equal texts
      log = {}
      pick.select(
        { "same", "same" },
        { engine = "telescope", prompt = "P", initial_index = 2 },
        choice
      )
      eq({ call.title, call.cursor, call.rows[2].shown }, { "P", 2, "same" })
      call.choose(2, {})
      settle()
      pick.select({ "same" }, { engine = "telescope" }, choice)
      call.closed()
      settle()
      eq(log, { "choice same 2", "choice nil nil" })
    end)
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
    for name, mod in pairs(loaded) do
      local kept = package.loaded[name]
      package.loaded[name] = mod
      later(function()
        package.loaded[name] = kept
      end)
    end
    local there = 0
    H.with_patched(vim.fn, "executable", function()
      return there
    end, function()
      eq(select(2, pick.serves("fzf-lua")), "fzf-lua: the program fzf is not installed")
      there = 1
      eq({ pick.serves("fzf-lua") }, { true })
      local handle, why = pick.list(ends({ engine = { "fzf-lua", "kit" } }))
      eq(handle, nil)
      eq(why, "fzf-lua: failed to open (fzf-lua opened nothing)")
      quiet(before, "a call of fzf-lua that is over")

      local actions, lines, exec
      loaded["fzf-lua"].fzf_exec = function(l, o)
        lines, exec, actions = l, o, o.actions
        return coroutine.create(function() end)
      end
      local sel
      pick.list(ends({
        engine = "fzf-lua",
        title = "T",
        query = "q",
        cursor_key = "b",
        actions = {
          a = { key = "<M-a>", fn = function() end },
          b = { key = "<C-CR>", fn = function() end },
        },
        on_select = function(_, s)
          sel = s
        end,
      }))
      eq(lines, { "a\t1", "b\t2" }, "a row and its hidden place")
      eq({ exec.prompt, exec.query, exec.keymap.fzf.load }, { "T> ", "q", "pos(2)" })
      eq(exec.fzf_opts["--multi"], true)
      eq({ type(actions["alt-a"]), type(actions["ctrl-enter"]) }, { "function", "function" })
      actions.default({ "b\t2", "a\t1" })
      vim.wait(50)
      eq({ sel.current, sel.items }, { "a", { "a", "b" } }, "marked in another order")
    end)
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
    later(off)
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
    later(off)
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
    local kept = package.loaded["lib.nvim.pick.engines"]
    package.loaded["lib.nvim.pick.engines"] = nil
    later(function()
      package.loaded["lib.nvim.pick.engines"] = kept
    end)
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
    later(off)
    pick.list(ends({ query = "first" })).set_items({ "c" })
    eq({ got[1].query, got[2].query }, { "first", "first" })
    eq(package.loaded["lib.nvim.pick.engines"], nil)
    off()
  end

  -- ── the end of a list in a terminal ─────────────────────────────────────────
  do
    local closing = require("lib.nvim.pick.engines.closing")
    local get_mode, told = vim.api.nvim_get_mode, 0
    later(function()
      vim.api.nvim_get_mode = get_mode
    end)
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
    later(function()
      vim.notify = notify
    end)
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
    later(off)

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
    later(function()
      fake:restore()
    end)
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

return function(H)
  local pick = require("lib.nvim.pick")
  require("lib.nvim.pick.engines")
  ---What the stand-ins of this spec take the place of.
  local function world()
    local out = { notify = vim.notify, mode = vim.api.nvim_get_mode, answers = pick.available() }
    out.executable, out.ui_select = vim.fn.executable, vim.ui.select
    for name, mod in pairs(package.loaded) do
      if name:match("^telescope") or name:match("^fzf%-lua") or name == "lib.nvim.pick.engines" then
        out[name] = mod
      end
    end
    return out
  end

  local before, undo = world(), {}
  local fine, err = pcall(parts, H, function(fn)
    undo[#undo + 1] = fn
  end)
  for i = #undo, 1, -1 do
    undo[i]()
  end
  if not fine then
    error(err, 0)
  end
  local after = world()
  for name, value in pairs(vim.tbl_extend("keep", {}, before, after)) do
    H.ok(before[name] == value and after[name] == value, "a stand-in is left: " .. name)
  end
end
