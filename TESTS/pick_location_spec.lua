-- TESTS/pick_location_spec.lua -- `location` of `lib.nvim.pick.list`: the place of a row as a preview, a split, an entry
-- of the quickfix list, and the one end of the call. The keys of the real engines: pick_location_real_spec.lua.

---@diagnostic disable: need-check-nil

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
  local place = require("lib.nvim.pick.engines.place")
  local api, uv = vim.api, vim.uv or vim.loop

  local dir = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(dir, "p")
  dir = vim.fs.normalize(uv.fs_realpath(dir), { expand_env = false })
  local cwd = vim.fn.getcwd()
  local said = {}
  local asked = {}
  local dialog = require("lib.nvim.ui.dialog")
  local kept = { notify = vim.notify, yesno = dialog.yesno, uis = api.nvim_list_uis }

  local function has(text, part, msg)
    ok(
      type(text) == "string" and text:find(part, 1, true),
      ("%s: %s in %s"):format(msg or "text", part, tostring(text))
    )
  end
  ---@param name string
  ---@param lines string[]
  local function file(name, lines)
    vim.fn.writefile(lines, dir .. "/" .. name)
    return dir .. "/" .. name
  end
  ---A leave() that ends at once, and what it was told.
  local log
  local function leave(how, run)
    log[#log + 1] = how
    if run then
      run()
    end
    return true
  end
  local function reset()
    log, said, asked = {}, {}, {}
    vim.cmd("silent! tabonly! | silent! only! | enew!")
  end

  local fine, err = xpcall(function()
    vim.notify = function(text)
      said[#said + 1] = text
    end
    local items = {}

    -- ── the place ─────────────────────────────────────────────────────────────
    vim.cmd.cd(vim.fn.fnameescape(dir))
    local places = place.new(function(item)
      if item == "raise" then
        error("broken location", 0)
      end
      return item
    end, function(row)
      return items[row]
    end)
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    items = {
      { file = "a.txt", lnum = 2.7, col = -3 },
      { file = dir .. "/$HOME.txt", lnum = math.huge },
      { file = "" },
      { lnum = 3 },
      "raise",
      "raise",
      { file = "~/x", lnum = 0 / 0 },
      { file = "a\nb" },
    }
    eq(
      places.at(1),
      { file = dir .. "/a.txt", lnum = 2, col = 1 },
      "relative to the directory of then"
    )
    eq(places.at(2).file, dir .. "/$HOME.txt", "a name is not expanded")
    ok(places.at(2).lnum < 2 ^ 32, "a line the editor takes")
    reset()
    for _, row in ipairs({ 3, 4, 5, 6, 8, 9 }) do
      eq(places.at(row), nil, "nowhere: " .. row)
    end
    eq(places.at(nil), nil, "no row")
    eq(#said, 1, "a location() that raises is told once")
    has(said[1], "broken location")
    eq(places.at(7), { file = dir .. "/~/x" }, "~ is a name, no line is none")

    -- ── the preview ───────────────────────────────────────────────────────────
    file("b.lua", { "local a = 1", "return a\r" })
    items = {
      { file = dir .. "/b.lua", lnum = 99 },
      { file = dir .. "/none" },
      { file = dir },
      { file = file("with-a-nul", { "a\nb" }) },
      { file = file("long", { ("ä"):rep(3000) }) },
      { file = file("empty", {}) },
    }
    eq(
      places.preview(1),
      { ft = "lua", line = 2, lines = { "local a = 1", "return a" }, title = "b.lua" }
    )
    eq(places.preview(2).lines[1], "(not there)")
    eq(places.preview(3).lines[1], "(a folder)")
    eq(places.preview(4).lines[1], "(not a text)")
    ok(#places.preview(5).lines[1] <= 2001, "a long line is cut")
    eq(
      vim.fn.strtrans(places.preview(5).lines[1]):find("<", 1, true),
      nil,
      "between two characters"
    )
    eq(places.preview(6).lines, { "" }, "an empty file")
    eq(places.preview(7).lines, { "(no file)" })
    local big = io.open(dir .. "/big", "wb")
    big:write(("x"):rep(99) .. "\n")
    big:write((("y"):rep(99) .. "\n"):rep(12000))
    big:close()
    items[8] = { file = dir .. "/big", lnum = 11990 }
    has(places.preview(8).lines[1], "line 11990 is behind", "it does not show another line")
    file("one", { ("z"):rep(1100000) })
    items[9] = { file = dir .. "/one" }
    eq(#places.preview(9).lines[1], 2000, "one long line, and no line is asked for")
    items[9].lnum = 1
    eq(#places.preview(9).lines[1], 2000, "its first line is not behind")
    items[8].lnum = 5
    eq(places.preview(8).line, 5)

    -- ── another computer ──────────────────────────────────────────────────────
    -- a stand-in for every look at the disk: with one of these paths it fails the spec
    local looked = {}
    local function guarded(fn)
      return function(path, ...)
        if type(path) == "string" and path:find("nowhere-host", 1, true) then
          looked[#looked + 1] = path
          return nil
        end
        return fn(path, ...)
      end
    end
    items = {
      { file = "//nowhere-host/share/a.lua", lnum = 3 },
      { file = [[\\nowhere-host\share\a.lua]] },
      { file = "file://nowhere-host/share/a.lua" },
      { file = dir .. "/b.lua" },
      { file = dir .. "/none" },
      "nothing",
    }
    local answer
    dialog.yesno = function(question, _, cb)
      asked[#asked + 1] = question
      answer = cb
    end
    api.nvim_list_uis = function()
      return { {} }
    end
    H.with_patched(uv, "fs_stat", guarded(uv.fs_stat), function()
      H.with_patched(io, "open", guarded(io.open), function()
        H.with_patched(vim.fn, "bufadd", guarded(vim.fn.bufadd), function()
          for row = 1, 3 do
            eq(places.at(row).host, "nowhere-host", "computer of row " .. row)
            has(places.preview(row).lines[1], "On another computer: nowhere-host")
          end
          reset()
          eq(
            places.quickfix({ 1, 4, 3, 5, 6 }, {
              title = "Q",
              text = function(row)
                return "row " .. row
              end,
            }, leave),
            true
          )
          eq(log, { "quickfix" })
          eq(#vim.fn.getqflist(), 1, "only what may be looked at")
          has(said[1], "1 no file, 2 on another computer, 1 not there")
          reset()
          eq(
            places.quickfix({ 1 }, {
              title = "Q",
              text = function()
                return ""
              end,
            }, leave),
            false
          )
          eq({ log, #vim.fn.getqflist() }, { {}, 1 }, "nothing to put there: it stays as it was")

          for _, how in ipairs({ "vnew", "tab drop", "drop", "edit" }) do
            reset()
            eq(places.open(1, how, leave), true)
            eq(#asked, 1, how .. ": it asks")
            has(asked[1], "nowhere-host")
            eq(looked, {}, how .. ": nothing looked at it before the answer")
            eq(#api.nvim_list_wins(), 1, how .. ": nothing opened")
            answer(false)
            eq({ looked, #api.nvim_list_wins() }, { {}, 1 }, how .. ": a no is a no")
          end
          answer(true)
          ok(#looked > 0, "after a yes it is looked at")
          has(said[#said], "not there, nothing was opened")
          eq(api.nvim_buf_get_name(0), "")

          -- an action that takes the place itself
          local reached = {}
          local function run(loc)
            reached[#reached + 1] = loc.file
          end
          reset()
          looked = {}
          eq(places.reach(1, run), true)
          eq({ #asked, reached, looked }, { 1, {}, {} }, "it is asked about before")
          answer(false)
          eq({ reached, looked }, { {}, {} }, "a no")
          answer(true)
          eq(#reached, 1, "a yes")
          eq(places.reach(4, run), true)
          eq({ #asked, reached[2] }, { 1, dir .. "/b.lua" }, "a file on this one: at once")
          eq(places.reach(6, run), false)
          eq(#reached, 2)
          has(said[#said], "this row is no file, nothing was done")

          -- the answer comes when the user is elsewhere, or the window is gone
          for _, away in ipairs({ "new | only", "edit elsewhere" }) do
            reset()
            looked = {}
            vim.cmd("noautocmd file start-" .. away:match("%a+") .. " | setlocal bufhidden=hide")
            places.open(1, "vsplit", leave)
            vim.cmd(away)
            looked = {}
            answer(true)
            has(said[#said], "not opened", away)
          end
        end)
      end)
    end)
    reset()
    H.with_patched(api, "nvim_list_uis", function()
      return {}
    end, function()
      places.open(1, "split", leave)
      has(said[1], "nobody can be asked")
    end)

    -- the computer the user works on is no other one
    reset()
    vim.cmd("noautocmd file //nowhere-host/project/x.lua")
    local at_home = place.new(function()
      return { file = "//Nowhere-Host/project/y.lua" }
    end, function() end)
    vim.cmd("enew!")
    eq(at_home.at(1).host, nil, "that of the current file")

    -- ── opening ───────────────────────────────────────────────────────────────
    local names = { "$HOME.txt", "100%.txt", "a#b.txt", "with blank.txt", "+3.txt", "x`y`.txt" }
    if vim.fn.has("win32") == 0 then
      names[#names + 1] = "*?[a].txt"
      names[#names + 1] = "a|b\\c.txt"
    end
    for _, name in ipairs(names) do
      local path = file(name, { "one", "two two", "three" })
      items = { { file = path, lnum = 2, col = 5 } }
      reset()
      eq(places.preview(1).lines[2], "two two", name)
      eq(places.open(1, "vsplit", leave), true)
      eq({ log, said }, { { "vsplit" }, {} }, name)
      eq(vim.fs.normalize(api.nvim_buf_get_name(0), { expand_env = false }), path, name)
      eq(api.nvim_win_get_cursor(0), { 2, 4 }, name)
      reset()
      vim.fn.setqflist({}, " ")
      places.quickfix({ 1 }, {
        title = "Names",
        text = function()
          return "text"
        end,
      }, leave)
      local entry = vim.fn.getqflist()[1]
      eq(
        vim.fs.normalize(api.nvim_buf_get_name(entry.bufnr), { expand_env = false }),
        path,
        "quickfix: " .. name
      )
      eq({ entry.lnum, entry.col, entry.text }, { 2, 5, "text" })
      eq(vim.fn.getqflist({ title = 1 }).title, "Names")
    end

    local path = file("c.txt", { "one", "two" })
    for _, case in ipairs({
      { "new", "split", 2, 1 },
      { "rightbelow vnew", "vsplit", 2, 1 },
      { "tabedit", "tab", 1, 2 },
      { "tab drop", "tabdrop", 1, 2 },
      { "tabdrop", "tabdrop", 1, 2 },
      { "drop", "drop", 1, 1 },
      { "edit", "edit", 1, 1 },
    }) do
      reset()
      vim.cmd("setlocal bufhidden=hide")
      vim.cmd("silent! bwipeout! " .. vim.fn.bufnr(path))
      items = { { file = path, lnum = 77, col = 99 } }
      eq(places.open(1, case[1], leave), true)
      eq(log, { case[2] }, case[1] .. ": what the caller is told")
      eq({ #api.nvim_list_wins(), #api.nvim_list_tabpages() }, {
        case[4] == 2 and 2 or case[3],
        case[4],
      }, case[1])
      eq(api.nvim_win_get_cursor(0), { 2, 2 }, case[1] .. ": limited to the file")
      eq(said, {})
    end
    reset()
    vim.cmd("edit " .. path .. " | tabnew")
    places.open(1, "tabdrop", leave)
    eq(#api.nvim_list_tabpages(), 2, "tabdrop goes to the tab that has it")
    eq(vim.fn.tabpagenr(), 1)

    -- what cannot be opened: the list is not left
    reset()
    items = { { file = dir .. "/none" }, "nothing" }
    eq({ places.open(1, "split", leave), places.open(2, "split", leave) }, { false, false })
    eq({ log, #api.nvim_list_wins() }, { {}, 1 })
    has(said[1], "not there")
    has(said[2], "no file")
    -- a call that is over
    items = { { file = path } }
    local function over()
      return false
    end
    eq(places.open(1, "split", over), false)
    vim.fn.setqflist({}, " ")
    eq(
      places.quickfix({ 1 }, {
        title = "",
        text = function()
          return ""
        end,
      }, over),
      false
    )
    eq({ #api.nvim_list_wins(), #vim.fn.getqflist() }, { 1, 0 }, "nothing is done for it")
    -- an open that Neovim refuses
    reset()
    api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
    H.with_patched(vim.o, "hidden", false, function()
      places.open(1, "edit", leave)
    end)
    has(said[1], "could not open")
    vim.bo.modified = false
    -- the list of a window, added to
    reset()
    for _, add in ipairs({ false, true }) do
      places.quickfix({ 1 }, {
        title = "L",
        text = function()
          return ""
        end,
        add = add,
        win = 0,
      }, leave)
    end
    eq({ log, #vim.fn.getloclist(0) }, { { "loclist", "loclist" }, 2 })

    -- ── the call ──────────────────────────────────────────────────────────────
    local adapter, call = "lib.nvim.pick.engines.telescope", nil
    local engines = require("lib.nvim.pick.engines")
    H.with_patched(package.loaded, adapter, {
      open = function(c)
        call = c
        return { close = function() end }
      end,
    }, function()
      H.with_patched(engines, "missing", function() end, function()
        local ends
        local function open(more)
          ends = {}
          return pick.list(vim.tbl_extend("force", {
            engine = "telescope",
            items = { "a", "b" },
            on_select = function(item)
              ends[#ends + 1] = "select " .. item
            end,
            on_cancel = function(...)
              ends[#ends + 1] = "cancel " .. select("#", ...) .. " " .. tostring((...))
              ends[#ends + 1] = #api.nvim_list_wins()
            end,
          }, more or {}))
        end
        reset()
        open()
        eq(call.places, nil, "without location the adapter is told nothing")
        local handle = open({
          location = function(item)
            return item == "b" and { file = path } or nil
          end,
        })
        eq(call.places.at(1), nil)
        eq(call.places.at(2).file, path)
        eq(call.places.open(2, "split", call.leave), true)
        eq(handle.is_closed(), true)
        call.closed()
        call.closed()
        vim.wait(30)
        eq(ends, { "cancel 1 split", 1 }, "one end, before the split")
        eq(#api.nvim_list_wins(), 2)
        eq(call.leave("split"), false, "it is over")
        call.choose(2, {})
        vim.wait(30)
        eq(#ends, 2)
        eq(#said, 2, "and the user is told")

        -- opened again when the working directory is another one
        reset()
        vim.cmd.cd(vim.fn.fnameescape(dir))
        handle = open({
          location = function()
            return { file = "c.txt" }
          end,
        })
        vim.cmd.cd(vim.fn.fnameescape(cwd))
        handle.set_items({ "a" })
        eq(call.places.at(1).file, path, "relative to where it was opened first")
        handle.close()

        reset()
        open({ on_cancel = false, location = function() end })
        eq(call.leave("vsplit"), true)
        vim.wait(30)
        open({ location = function() end })
        call.closed()
        vim.wait(30)
        eq(ends[1], "cancel 0 nil", "a dismissal has no how")
      end)
    end)

    -- ── who knows it ──────────────────────────────────────────────────────────
    eq(pick.available("location"), true, "without a provider")
    local off = pick.register("old", {
      list = function() end,
      available = function()
        return true
      end,
    })
    eq(pick.available("location"), false, "a provider that says yes to anything")
    local report = {}
    local function line(text)
      report[#report + 1] = text
    end
    pick.health({ start = line, ok = line, info = line, warn = line })
    has(table.concat(report, "\n"), "`old` does not know the places of rows")
    off()
    local fake = pick.testing.fake()
    eq(pick.available("location"), true, "the stand-in")
    local how
    pick.list({
      items = { 1 },
      location = function() end,
      on_cancel = function(h)
        how = h
      end,
    })
    fake:leave("vsplit")
    eq(how, "vsplit")
    pick.list({ items = { 1 } })
    eq(pcall(fake.leave, fake, "vsplit"), false, "without location there is no such key")

    -- ── brought back by the engine ────────────────────────────────────────────
    do
      local told = {}
      ---@param more table|nil
      local function open(more)
        told = {}
        return pick.list(vim.tbl_extend("force", {
          items = { "a", "b" },
          location = function() end,
          on_select = function(item)
            told[#told + 1] = item
          end,
          on_cancel = function(...)
            told[#told + 1] = select("#", ...) == 0 and "dismissed" or ...
          end,
        }, more or {}))
      end
      open()
      local first = fake.calls[#fake.calls].on_select
      fake:pick("a")
      eq(fake:resume(), true)
      eq(pcall(fake.resume, fake), false, "a round that is still open")
      first("late")
      eq(told, { "a" }, "the callback of a round before reaches nobody")
      fake:leave("split")
      eq(fake:resume(), true)
      fake:cancel()
      fake.calls[#fake.calls].on_select("again")
      fake.calls[#fake.calls].on_cancel("tab")
      eq(told, { "a", "split", "dismissed" }, "each round has one end")
      eq(fake:resume(), true, "after a dismissal")
      fake:pick("b")
      eq(told, { "a", "split", "dismissed", "b" })

      open({ location = false })
      fake:pick("a")
      eq({ fake:resume() }, { false }, "without location")

      open().close()
      eq({ fake:resume() }, { false }, "closed by its caller")
      local handle = open()
      fake:pick("a")
      handle.close()
      eq({ fake:resume() }, { false }, "closed by its caller, once it was over")

      vim.cmd("new")
      open()
      fake:pick("a")
      vim.cmd("close")
      local again, why = fake:resume()
      eq(again, false)
      has(why, "the window this list was opened from is closed")

      -- from a float that is gone by the time the list is there
      local float =
        api.nvim_open_win(0, true, { relative = "editor", row = 1, col = 1, width = 9, height = 2 })
      open()
      api.nvim_win_close(float, true)
      fake:pick("a")
      eq(fake:resume(), true, "from a float")
      fake:cancel()

      -- a provider that closes and opens a list for `set_items`: the one before stays over
      local lists = {}
      local gone = pick.register("closes", {
        location = true,
        list = function(o)
          lists[#lists + 1] = o
          return { close = function() end }
        end,
      })
      handle = open()
      handle.set_items({ "c" })
      eq(#lists, 2)
      lists[2].on_select("c")
      eq(lists[1].resumed(), nil, "replaced")
      eq(type(lists[2].resumed()), "table", "the one in its place")
      open({ location = false })
      eq(lists[3].resumed, nil)
      gone()
    end
    fake:restore()

    -- ── the kit: a preview ────────────────────────────────────────────────────
    reset()
    file("kit.lua", { "local kit_text = 1", "return 2" })
    local handle = pick.list({
      engine = "kit",
      items = { "x" },
      location = function()
        return { file = dir .. "/kit.lua", lnum = 9 }
      end,
    })
    local shown
    vim.wait(1000, function()
      for _, win in ipairs(api.nvim_list_wins()) do
        if
          api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, 1, false)[1] == "local kit_text = 1"
        then
          shown = api.nvim_win_get_cursor(win)
        end
      end
      return shown ~= nil
    end)
    eq(shown, { 2, 0 }, "the kit shows the place")
    handle.close()
  end, debug.traceback)

  vim.notify, dialog.yesno, api.nvim_list_uis = kept.notify, kept.yesno, kept.uis
  vim.cmd.cd(vim.fn.fnameescape(cwd))
  vim.fn.setqflist({}, "f")
  vim.cmd("stopinsert | silent! tabonly! | silent! only! | silent! %bwipeout!")
  vim.fn.delete(dir, "rf")
  if not fine then
    error(err, 0)
  end
end
