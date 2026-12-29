-- TESTS/pick_spec.lua — lib.nvim.pick without a provider (kit.select, kit.picker, fs.fast answer) and the
-- provider seam (register, fake, reopen, error fallback).

---@diagnostic disable: need-check-nil

return function(H)
  local eq, ok = H.eq, H.ok
  local pick = require("lib.nvim.pick")

  local function keys(k)
    vim.api.nvim_feedkeys(vim.keycode(k), "x", false)
    vim.wait(40)
  end

  ---Rows of the results slot of the open picker.
  local function rows()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == "lib-kit-picker-results" then
        return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      end
    end
    return nil
  end

  local function wait_rows(n)
    vim.wait(3000, function()
      local r = rows()
      return r ~= nil and #r == n and (n == 0 or r[1] ~= "")
    end, 10)
    return rows()
  end

  local function close_all()
    for _ = 1, 3 do
      if rows() then
        keys("<Esc>")
      end
    end
  end

  -- ── register / available ────────────────────────────────────────────────────
  eq(pick.available(), "kit", "no provider: the kit answers")
  eq(pick.available("select"), true, "select is served by the fallback")
  eq(pick.available("builtin:buffers"), true, "a fallback builtin is served")
  eq(
    pick.available("builtin:git_branches"),
    false,
    "an engine-only builtin is not served without one"
  )
  eq(pick.available("nonsense"), false, "an unknown thing is not served, and not an error")

  do
    local off = pick.register("spec-a", { select = function() end })
    eq(pick.available(), "spec-a", "the registered provider answers")
    eq(pick.available("select"), true)
    eq(pick.available("files"), true, "files falls back")
    off()
    eq(pick.available(), "kit", "unregister takes it back")
    pick.register("spec-a", {})
    pick.register("spec-b", {})
    pick.unregister("spec-b")
    eq(pick.available(), "spec-a", "the previous one answers again")
    pick.unregister("spec-a")
  end

  -- ── select, fallback ────────────────────────────────────────────────────────
  do
    local calls = {}
    pick.select({ "same", "same", "other" }, { prompt = "P" }, function(item, idx)
      calls[#calls + 1] = { item, idx }
    end)
    vim.wait(100, function()
      return rows() ~= nil
    end)
    keys("<Esc>") -- not the chooser's key set: close whatever is open
    close_all()
    vim.wait(100, function()
      return #calls > 0
    end)
    eq(#calls, 1, "a dismissal calls once")
    eq(calls[1][1], nil, "dismissal item is nil")
    eq(calls[1][2], nil, "dismissal index is nil")

    local empty
    pick.select({}, {}, function(item, idx)
      empty = { item, idx, called = true }
    end)
    ok(empty == nil, "an empty list answers on the next turn, not inside the call")
    vim.wait(100, function()
      return empty ~= nil
    end)
    eq(empty and empty.called, true, "empty list is a dismissal")
    eq(empty[1], nil)
  end

  -- the dialog hook answers a kit.select by index: equal texts stay apart, the ORIGINAL item comes back
  do
    local hook = require("lib.nvim.ui.kit.hook")
    local saved = hook.get()
    hook.set(function(kind)
      if kind == "select" then
        return true, 2
      end
    end)
    local got = {}
    local first, second = { n = 1 }, { n = 2 }
    pick.select({ first, second }, {
      format_item = function()
        return "same text"
      end,
    }, function(item, idx)
      got[#got + 1] = { item, idx }
    end)
    vim.wait(200, function()
      return #got > 0
    end)
    hook.set(saved)
    eq(#got, 1, "answered once")
    ok(got[1][1] == second, "the original item, not its text")
    eq(got[1][2], 2, "index of the second of two equal texts")
  end

  -- ── list, fallback ──────────────────────────────────────────────────────────
  do
    local got = {}
    local items = { { id = 1, t = "alpha" }, { id = 2, t = "beta" }, { id = 3, t = "gamma" } }
    local h = pick.list({
      items = items,
      key = function(i)
        return i.id
      end,
      text = function(i)
        return i.t
      end,
      on_select = function(item, sel)
        got.select = { item.t, #sel.items, sel.current.t }
      end,
      on_cancel = function()
        got.cancel = (got.cancel or 0) + 1
      end,
    })
    ok(h ~= nil, "a handle")
    eq(h.current().t, "alpha", "cursor on the first row")
    keys("<Down>")
    eq(h.current().t, "beta", "cursor moves")
    -- set_items keeps the cursor item (by key), a changed list around it
    h.set_items({ { id = 0, t = "zero" }, items[2], items[3] })
    eq(h.current().t, "beta", "the cursor stays on its item by key")
    keys("<CR>")
    eq(got.select and got.select[1], "beta", "on_select gets the item")
    eq(got.select and got.select[2], 1, "selection items is the current item")
    vim.wait(60)
    eq(got.cancel, nil, "a submit is never also a cancel")
    eq(h.is_closed(), true)
  end

  do
    local got = { cancel = 0, select = 0 }
    local h = pick.list({
      items = { "a", "b" },
      on_select = function()
        got.select = got.select + 1
      end,
      on_cancel = function()
        got.cancel = got.cancel + 1
      end,
    })
    keys("<Esc>")
    vim.wait(100, function()
      return got.cancel > 0
    end)
    h.close()
    vim.wait(60)
    eq(got.cancel, 1, "a dismissal cancels exactly once")
    eq(got.select, 0)
  end

  -- marks and the selection
  do
    local got
    pick.list({
      items = { "a", "b", "c" },
      on_select = function(item, sel)
        got = { item, sel.items }
      end,
    })
    keys("<Tab>") -- marks a, moves to b
    keys("<Tab>") -- marks b, moves to c
    keys("<CR>")
    eq(got and got[1], "c", "the item under the cursor")
    eq(got and #got[2], 2, "marked items are the selection")
    eq(got and got[2][1], "a")
  end

  -- mark_key: beside <Tab>, and where an action has <Tab>
  do
    local got
    local function choose(sel)
      got = table.concat(sel.marked, ",")
    end
    local function open(more)
      got = nil
      return pick.list(vim.tbl_extend("force", {
        items = { "a", "b", "c" },
        mark_key = "<C-Space>",
        on_select = function(_, sel)
          choose(sel)
        end,
      }, more or {}))
    end
    open()
    keys("<C-Space>")
    keys("<Tab>")
    keys("<CR>")
    eq(got, "a,b", "mark_key marks and moves on, <Tab> as before")
    open({ actions = { fav = { key = "<Tab>", fn = choose } } })
    keys("<C-Space>")
    keys("<C-Space>")
    keys("<Tab>")
    eq(got, "a,b", "mark_key where an action has <Tab>")

    -- what an engine is asked for
    local seen
    local undo = pick.register("spec-mark-key", {
      list = function(o)
        seen = o.mark_key or "none"
        return { close = function() end }
      end,
    })
    open()
    eq(seen, "<C-Space>", "a provider gets it")
    open({ marks = false })
    eq(seen, "none", "not without marks")
    open({ actions = { x = { key = "<c-space>", fn = choose } } })
    eq(seen, "none", "an action on the same key wins")
    local notify, told = vim.notify, 0
    vim.notify = function()
      told = told + 1
    end
    open({ mark_key = "m" })
    vim.notify = notify
    eq(seen .. told, "none1", "a letter is typed: told, not bound")
    if type(undo) == "function" then
      undo()
    else
      pick.unregister("spec-mark-key")
    end
  end

  -- close() ends without on_cancel; a closing action ends without either
  do
    local got = { cancel = 0, select = 0, act = 0 }
    local h = pick.list({
      items = { "a" },
      query = "a",
      on_cancel = function()
        got.cancel = got.cancel + 1
      end,
      on_select = function()
        got.select = got.select + 1
      end,
      actions = {
        keep = {
          key = "<C-k>",
          close = false,
          fn = function(sel)
            got.act = got.act + 1
            got.kept = sel.current
          end,
        },
        quit = {
          key = "<C-q>",
          fn = function(sel)
            got.quit = sel.current
            got.typed = sel.query
          end,
        },
      },
    })
    keys("<C-k>")
    eq(got.act, 1, "action ran")
    eq(got.kept, "a", "action sees the selection")
    eq(h.is_closed(), false, "close = false keeps the list open")
    keys("<C-q>")
    vim.wait(100)
    eq(got.quit, "a", "the closing action ran with the item")
    eq(got.typed, "a", "... and with the words of the prompt")
    eq(h.is_closed(), true)
    eq(got.cancel, 0, "a closing action is no cancel")
    eq(got.select, 0)
    local h2 = pick.list({
      items = { "a" },
      on_cancel = function()
        got.cancel = got.cancel + 1
      end,
    })
    h2.close()
    vim.wait(100)
    eq(got.cancel, 0, "close() is silent")
  end

  -- streaming producer: batches arrive, done ends, set_title works
  do
    local emit_batch
    local h = pick.list({
      items = function(emit)
        emit_batch = emit
        emit({ "one" })
      end,
      title = "T",
    })
    wait_rows(1)
    emit_batch({ "two", "three" })
    local r = wait_rows(3)
    eq(r and #r, 3, "streamed batches are shown")
    h.set_title("U")
    emit_batch({}, true)
    eq(h.is_done(), true, "the last batch ends the stream")
    h.append({ "four" })
    eq(#wait_rows(4), 4, "append adds rows")
    close_all()
  end

  -- initial query filters at once
  do
    pick.list({ items = { "apple", "banana", "avocado" }, query = "av" })
    local r = wait_rows(1)
    eq(r and #r, 1, "the query filters the rows")
    ok(r and r[1]:find("avocado", 1, true) ~= nil, "the matching row")
    close_all()
  end

  -- preview: a description is drawn
  do
    local f = H.tmpfile(".txt")
    vim.fn.writefile({ "first", "second" }, f)
    pick.list({
      items = { f },
      preview = function(item)
        return { file = item }
      end,
    })
    wait_rows(1)
    local drawn
    vim.wait(500, function()
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
        if lines[1] == "first" and lines[2] == "second" then
          drawn = true
        end
      end
      return drawn
    end, 10)
    eq(drawn, true, "a file description is read into the preview")
    close_all()
  end

  -- ── files, grep, smart (fallback) ───────────────────────────────────────────
  do
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir .. "/sub", "p")
    vim.fn.writefile({ "needle here", "x" }, dir .. "/a.txt")
    vim.fn.writefile({ "nothing" }, dir .. "/sub/b.lua")
    local function files_via(op, opts)
      local got
      pick[op](vim.tbl_extend("force", { roots = { dir } }, opts or {}, {
        on_select = function(item)
          got = item
        end,
      }))
      return function()
        return got
      end
    end
    local result = files_via("files", { glob = "*.lua" })
    local r = wait_rows(1)
    ok(r and #r == 1 and r[1]:find("sub/b.lua", 1, true) ~= nil, "glob keeps the matching file")
    keys("<CR>")
    vim.wait(100, function()
      return result() ~= nil
    end)
    ok(result() and result().file:find("b.lua", 1, true), "on_select gets the file")

    local all = files_via("smart")
    r = wait_rows(2)
    eq(r and #r, 2, "smart is files without a provider")
    keys("<Esc>")
    vim.wait(60)
    ok(all() == nil)

    if vim.fn.executable("rg") == 1 then
      local hit = files_via("grep", { query = "needle" })
      r = wait_rows(1)
      eq(r and #r, 1, "grep lists the hit")
      keys("<CR>")
      vim.wait(100, function()
        return hit() ~= nil
      end)
      eq(hit() and hit().lnum, 1, "the hit has its line")
      ok(hit() and hit().file:find("a.txt", 1, true), "and its file")
    else
      H.skipped("grep fallback", "rg not installed")
    end
    close_all()
    vim.fn.delete(dir, "rf")
  end

  do
    local fallback = require("lib.nvim.pick.fallback")
    local hit = fallback._parse_vimgrep([[C:/work/a b.lua:12:3:local x = "a:b"]])
    eq(hit.lnum, 12, "a drive letter does not break the vimgrep parse")
    eq(hit.col, 3)
    eq(hit.text, 'local x = "a:b"')
    eq(fallback._parse_vimgrep("no match here"), nil)
  end

  -- A chunk of `rg` output holds a thousand lines and more: what is copied out of it grows with its size,
  -- not with its square (counted in bytes, no time is taken). rg is a stand-in here.
  do
    local system, sub = vim.system, string.sub
    local stdout
    vim.system = function(_, o)
      stdout = o.stdout
      return { kill = function() end }
    end
    -- the runners have no `rg`: the stand-in is all this block needs
    local executable = rawget(vim.fn, "executable")
    vim.fn.executable = function()
      return 1
    end
    pick.grep({ query = "needle", roots = { "." } })
    vim.fn.executable = executable
    vim.system = system
    local lines = {}
    for i = 1, 400 do
      lines[i] = ("src/file%d.lua:%d:1:needle %d\r\n"):format(i, i, i)
    end
    local out = table.concat(lines)
    local cut = math.floor(#out / 2) + 3 -- in the middle of a line
    local first, second = out:sub(1, cut), out:sub(cut + 1)
    local copied = 0
    ---@diagnostic disable-next-line: duplicate-set-field
    string.sub = function(...) -- luacheck: ignore 122
      local part = sub(...)
      copied = copied + #part
      return part
    end
    local fine, err = pcall(function()
      stdout(nil, first)
      stdout(nil, second)
    end)
    string.sub = sub -- luacheck: ignore 122
    ok(fine, tostring(err))
    local r = wait_rows(400)
    eq(r and #r, 400, "every line of both chunks is a hit, the cut one too")
    ok(
      r and r[400]:find("needle 400", 1, true) and not r[400]:find("\r"),
      "in order, without the CR"
    )
    ok(copied < 4 * #out, "a chunk is not copied once per line: " .. copied .. " bytes of " .. #out)
    close_all()
  end

  -- ── builtin (fallback) ──────────────────────────────────────────────────────
  do
    eq(pick.builtin("no_such_builtin", {}), false, "an unknown builtin is not opened")
    local got
    eq(
      pick.builtin("colorschemes", {
        on_confirm = function(value)
          got = value
        end,
      }),
      true
    )
    wait_rows(#vim.fn.getcompletion("", "color"))
    keys("<CR>")
    eq(type(got), "string", "on_confirm gets the value, not an engine's entry")
    local cancelled
    pick.builtin("recent", {
      on_cancel = function()
        cancelled = true
      end,
    })
    keys("<Esc>")
    vim.wait(100, function()
      return cancelled
    end)
    eq(cancelled, true, "a builtin ends with on_cancel on a dismissal")
  end

  -- ── the fake and the provider seam ──────────────────────────────────────────
  do
    local fake = pick.testing.fake()
    eq(pick.available(), fake.name, "a fake answers")
    local got, twice = {}, 0
    pick.select({ "x", "y" }, { prompt = "Q" }, function(item, idx)
      twice = twice + 1
      got = { item, idx }
    end)
    eq(fake.calls[1].op, "select", "the call is recorded")
    eq(fake.calls[1].opts.prompt, "Q")
    fake:choose(2)
    fake.calls[1].on_choice("again", 1)
    eq(twice, 1, "on_choice is called once even when a provider calls twice")
    eq(got[1], "y")
    eq(got[2], 2)

    local picked
    pick.files({
      roots = { "/r" },
      on_select = function(item)
        picked = item
      end,
    })
    eq(fake.calls[2].op, "files")
    eq(fake.calls[2].opts.roots[1], "/r")
    fake:pick({ file = "/r/a" })
    eq(picked.file, "/r/a")

    local cancelled = 0
    pick.grep({
      on_cancel = function()
        cancelled = cancelled + 1
      end,
    })
    fake:cancel()
    fake.calls[3].on_cancel()
    eq(cancelled, 1, "on_cancel once")

    eq(
      pick.builtin("git_branches", {
        on_confirm = function(value)
          picked = value
        end,
      }),
      true,
      "a provider's builtin opens"
    )
    fake:pick("main")
    eq(picked, "main", "on_confirm through the provider")
    eq(pick.available("builtin:git_branches"), true)

    fake:restore()
    eq(pick.available(), "kit", "restore takes the fake away")
  end

  -- a provider that cannot refresh an open list: the facade reopens in the same place
  do
    local opened = {}
    local closed = 0
    pick.register("spec-noset", {
      list = function(opts)
        local inst = { opts = opts, items = opts.items, current_item = opts.items[2] }
        opened[#opened + 1] = inst
        return {
          current = function()
            return inst.current_item
          end,
          marked = function()
            return { inst.items[1] }
          end,
          close = function()
            closed = closed + 1
            -- an engine tells on_cancel when its window goes, a turn later
            vim.schedule(opts.on_cancel)
          end,
          is_closed = function()
            return false
          end,
        }
      end,
    })
    local cancelled = 0
    local h = pick.list({
      items = { { id = 1 }, { id = 2 } },
      key = function(i)
        return i.id
      end,
      on_cancel = function()
        cancelled = cancelled + 1
      end,
    })
    h.set_items({ { id = 1 }, { id = 2 }, { id = 3 } })
    eq(#opened, 2, "set_items reopens when the engine cannot refresh")
    eq(closed, 1, "the old one is closed")
    vim.wait(60)
    eq(opened[2].opts.cursor_key, 2, "at the same cursor item")
    eq(opened[2].opts.marked_keys[1], 1, "with the same marks")
    eq(#opened[2].opts.items, 3)
    eq(cancelled, 0, "a reopen is no cancel")
    h.append({ { id = 4 } })
    eq(#opened, 3, "append reopens too")
    eq(#opened[3].opts.items, 4)
    h.close()
    eq(cancelled, 0, "close() is silent")
    pick.unregister("spec-noset")
  end

  -- a provider that throws: the fallback answers, once
  do
    pick.register("spec-throws", {
      select = function()
        error("boom")
      end,
    })
    local hook = require("lib.nvim.ui.kit.hook")
    local saved = hook.get()
    hook.set(function()
      return true, 1
    end)
    local notified = {}
    local got = {}
    H.with_patched(vim, "notify", function(msg)
      notified[#notified + 1] = msg
    end, function()
      pick.select({ "only" }, {}, function(item)
        got[#got + 1] = item
      end)
      vim.wait(300, function()
        return #got > 0
      end)
    end)
    hook.set(saved)
    pick.unregister("spec-throws")
    eq(got[1], "only", "the fallback answers when the provider fails")
    eq(#got, 1)
    ok(notified[1] and notified[1]:find("select failed", 1, true) ~= nil, "and says why")
  end

  -- health
  do
    local lines = {}
    local report = {}
    for _, name in ipairs({ "start", "ok", "info", "warn" }) do
      report[name] = function(msg)
        lines[#lines + 1] = name .. ":" .. msg
      end
    end
    pick.health(report, "spec")
    eq(lines[1], "start:spec: picker", "a section named for the consumer")
    ok(
      vim.iter(lines):any(function(l)
        return l:find("no provider", 1, true) ~= nil
      end),
      "it says there is no provider"
    )
    pick.register("spec-h", {})
    lines = {}
    pick.health(report, "spec")
    ok(
      vim.iter(lines):any(function(l)
        return l:find("spec-h", 1, true) ~= nil
      end),
      "it names the provider"
    )
    pick.unregister("spec-h")
  end

  close_all()
  -- ── on_close and preview_window ─────────────────────────────────────────────
  do
    -- the kit: once for every way the list goes
    for _, way in ipairs({ "<CR>", "<Esc>", "close" }) do
      local log = {}
      local h = pick.list({
        items = { "a", "b" },
        on_close = function()
          log[#log + 1] = "close"
        end,
        on_select = function()
          log[#log + 1] = "select"
        end,
        on_cancel = function()
          log[#log + 1] = "cancel"
        end,
      })
      wait_rows(2)
      if way == "close" then
        h.close()
      else
        keys(way)
      end
      vim.wait(100)
      local want = ({ ["<CR>"] = "close select", ["<Esc>"] = "close cancel", close = "close" })[way]
      eq(table.concat(log, " "), want, "kit, on_close: " .. way)
    end

    -- a provider: the same, and for its actions
    local listed
    pick.register("spec-close", {
      available = function(what)
        return what ~= "preview_window"
      end,
      list = function(opts)
        listed = opts
        return {
          close = function()
            vim.schedule(opts.on_cancel)
          end,
          is_closed = function()
            return false
          end,
        }
      end,
    })
    eq(pick.preview_window(), false, "a provider says that it has no window")
    eq(pick.preview_window("fzf-lua"), false, "fzf-lua has none")
    eq(pick.preview_window("snacks"), true)

    local function open()
      local log = {}
      local h = pick.list({
        items = { "a" },
        on_close = function()
          log[#log + 1] = "close"
        end,
        on_select = function()
          log[#log + 1] = "select"
        end,
        on_cancel = function()
          log[#log + 1] = "cancel"
        end,
        actions = {
          go = {
            key = "<M-g>",
            fn = function()
              log[#log + 1] = "go"
            end,
          },
          stay = {
            key = "<M-s>",
            close = false,
            fn = function()
              log[#log + 1] = "stay"
            end,
          },
          shut = {
            key = "<M-q>",
            close = false,
            fn = function(_, handle)
              handle.close()
              log[#log + 1] = "shut"
            end,
          },
        },
      })
      return h, log
    end
    local function said(log)
      vim.wait(50)
      return table.concat(log, " ")
    end

    local h, log = open()
    eq(listed.on_close, nil, "the provider is not told to call it as well")
    listed.on_select("a")
    listed.on_cancel()
    eq(said(log), "close select", "a choice")
    h.close()
    eq(said(log), "close select", "closing what is over tells nothing")

    log = select(2, open())
    listed.on_cancel()
    eq(said(log), "close cancel", "a dismissal")

    h, log = open()
    h.close()
    eq(said(log), "close", "close() by the caller")

    h, log = open()
    listed.actions.go.fn({}, h)
    eq(said(log), "close go", "an action that closes")

    log = select(2, open())
    listed.actions.stay.fn({}, {})
    eq(said(log), "stay", "an action that stays open")
    listed.actions.shut.fn({}, {})
    eq(said(log), "stay close shut", "an action that closes through its handle")

    pick.unregister("spec-close")
    eq(pick.preview_window(), true, "the kit draws into a window")
  end
end
