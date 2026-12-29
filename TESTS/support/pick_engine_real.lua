---@diagnostic disable: need-check-nil
-- TESTS/support/pick_engine_real.lua -- the adapters of lib.nvim.pick.engines on the real telescope.nvim, fzf-lua and
-- snacks.nvim, without pickers.nvim: an embedded Neovim with an attached screen gets real keys. One spec per engine
-- (pick_engine_real_<engine>_spec.lua) calls it, each with a time of its own.
--
-- The plugins are looked for in $LIB_PICK_ENGINES_DIR, .deps/, beside this checkout and in the folder of lazy.nvim.
-- An engine that is not there is a skipped case with a reason; with LIB_PICK_ENGINES_REQUIRED (lib's CI), where the commits of TESTS/pick_engines.lua
-- are checked out, it is a failure.

---@param H table the harness
---@param name "telescope"|"snacks"|"fzf-lua"
return function(H, name)
  local ok = H.ok
  ---H.eq, for tables by what is in them.
  local function eq(got, want, msg)
    if type(want) == "table" then
      got, want = vim.inspect(got), vim.inspect(want)
    end
    H.eq(got, want, msg)
  end
  local spec_dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
  local root = vim.fs.normalize(vim.fn.fnamemodify(spec_dir .. "../..", ":p"))

  local engines = dofile(root .. "/TESTS/pick_engines.lua")

  local ENGINES = {
    telescope = {
      plugins = { "telescope.nvim", "plenary.nvim" },
      live = true,
      two_texts = true,
      -- opens, then fails
      half = [[
        local pickers = require("telescope.pickers")
        local new = pickers.new
        pickers.new = function(...)
          local p = new(...)
          local find = p.find
          p.find = function(self) find(self) error("broken engine") end
          return p
        end
        _G.mend = function() pickers.new = new end
      ]],
    },
    snacks = {
      plugins = { "snacks.nvim" },
      live = true,
      two_texts = true,
      half = [[
        local picker = require("snacks.picker")
        local pick = picker.pick
        picker.pick = function(o) pick(o) error("broken engine") end
        _G.mend = function() picker.pick = pick end
      ]],
    },
    ["fzf-lua"] = {
      plugins = { "fzf-lua" },
      program = "fzf",
      -- Every list is a new terminal with a Neovim and an fzf in it. On a busy machine an fzf alone in a terminal
      -- needed from 0.4 to 25 s to draw its first line (Windows, all processors in use), so the wait is for what is to
      -- be there and ends long after that.
      patience = 60000,
      half = [[
        local fzf = require("fzf-lua")
        local exec = fzf.fzf_exec
        fzf.fzf_exec = function(...) exec(...) error("broken engine") end
        _G.mend = function() fzf.fzf_exec = exec end
      ]],
    },
  }

  ---@param engine table
  ---@param dirs string[]
  local function run(engine, dirs)
    local home = vim.fn.tempname()
    local env = {}
    for _, kind in ipairs({ "CONFIG", "DATA", "STATE", "CACHE" }) do
      env["XDG_" .. kind .. "_HOME"] = home .. "/" .. kind:lower()
      vim.fn.mkdir(env["XDG_" .. kind .. "_HOME"], "p")
    end
    env.FZF_DEFAULT_OPTS = ""
    local chan = vim.fn.jobstart(
      { vim.v.progpath, "--embed", "--clean", "-n", "-i", "NONE" },
      { rpc = true, env = env }
    )
    assert(chan > 0, "could not start an embedded Neovim: " .. tostring(chan))

    local function lua(code, ...)
      return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
    end
    local function keys(k)
      vim.rpcrequest(chan, "nvim_input", k)
    end
    ---@param what string
    ---@param code string  Lua that returns whether it is so
    local function wait(what, code, ...)
      local args = vim.F.pack_len(...)
      local there = vim.wait(engine.patience or 5000, function()
        return lua(code, vim.F.unpack_len(args)) == true
      end, 20)
      if not there then
        error(
          ("%s: %s; log %s; screen:\n%s"):format(
            name,
            what,
            lua("return vim.inspect(_G.LOG)"),
            lua("return _G.shown()")
          )
            .. (engine.program and dofile(root .. "/TESTS/support/pick_red.lua")(lua) or ""),
          0
        )
      end
    end
    local function visible(text)
      wait("shows " .. text, "return _G.shown():find(..., 1, true) ~= nil", text)
      if engine.program then
        wait("fzf has read its list", "return not _G.reading()")
      end
      vim.wait(150) -- the engine is in Insert mode a moment after it is drawn
    end
    ---The cursor is on row `n`. An engine that cannot say it: fzf draws its rows first and goes to the asked one when
    ---it has read all of them, a key in between is for the first row. That one is the row drawn unlike all others, so
    ---the list has three rows or more.
    ---@param n integer
    local function on(n)
      if engine.live then
        vim.wait(150)
      else
        wait("the cursor on row " .. n, "return _G.cursor_row() == ...", n)
      end
    end
    local function gone(text)
      wait("no longer shows " .. text, "return _G.shown():find(..., 1, true) == nil", text)
    end
    ---The one end there was, after a while in which a second one would have come.
    ---@param want string[]
    local function ended(want, msg)
      if #want > 0 then
        wait(msg, "return #_G.LOG >= ...", #want)
      end
      wait(msg .. ": the window is gone", "return _G.floats() == 0")
      vim.wait(120)
      eq(lua("return _G.LOG"), want, name .. ": " .. msg)
    end
    ---@param more? string  Fields that are laid over the options
    ---@param op? string
    local function open(more, op)
      lua(
        [[
        _G.LOG = {}
        local op, more = ...
        _G.OPENED, _G.WHY = _G["open_" .. op](more)
      ]],
        op or "list",
        more or "{}"
      )
    end

    local done, err = pcall(function()
      vim.rpcrequest(chan, "nvim_ui_attach", 120, 40, { rgb = true })
      lua(
        [[
        local root, dirs, engine = ...
        for _, dir in ipairs(dirs) do vim.opt.rtp:append(dir) end
        vim.opt.rtp:prepend(root)
        vim.o.swapfile = false
        _G.pick, _G.ENGINE, _G.LOG = require("lib.nvim.pick"), engine, {}
        function _G.log(...) table.insert(_G.LOG, table.concat(vim.tbl_map(tostring, { ... }), " ")) end
        function _G.floats()
          local n = 0
          for _, w in ipairs(vim.api.nvim_list_wins()) do
            if vim.api.nvim_win_get_config(w).relative ~= "" then n = n + 1 end
          end
          return n
        end
        function _G.shown()
          local out = {}
          for _, w in ipairs(vim.api.nvim_list_wins()) do
            local cfg = vim.api.nvim_win_get_config(w)
            if cfg.relative ~= "" then
              for _, part in ipairs(type(cfg.title) == "table" and cfg.title or {}) do out[#out + 1] = part[1] end
              vim.list_extend(out, vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false))
            end
          end
          return (table.concat(out, "\n"):gsub("\n[ │]*%f[\n]", ""))
        end
        ---Whether fzf still reads its list: then it turns a spinner before its count, and has not yet gone to
        ---the row that was asked for.
        function _G.reading()
          for _, buf in ipairs(vim.api.nvim_list_bufs()) do
            if vim.bo[buf].buftype == "terminal" then
              for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
                for _, turn in ipairs({ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }) do
                  if line:find(turn .. " %d+/%d+") then return true end
                end
              end
            end
          end
          return false
        end
        function _G.cursor_row()
          for _, w in ipairs(vim.api.nvim_list_wins()) do
            local buf = vim.api.nvim_win_get_buf(w)
            if vim.bo[buf].buftype == "terminal" then
              vim.cmd("redraw")
              local seen, rows = {}, {}
              for lnum, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
                -- a row begins with fzf's bar, before 0.5x with ">" or a blank; there the count has a line of its own
                local col = line:match("^▌%s*()%S")
                  or (not line:find("%d+/%d+") and line:match("^[> ] ()%S"))
                if col then
                  local at = vim.fn.screenpos(w, lnum, col)
                  local attr = vim.fn.screenattr(at.row, at.col)
                  rows[#rows + 1] = attr
                  seen[attr] = (seen[attr] or 0) + 1
                end
              end
              for i, attr in ipairs(rows) do
                if #rows > 2 and seen[attr] == 1 and vim.tbl_count(seen) == 2 then return i end
              end
            end
          end
          return nil
        end
        _G.ITEMS = {
          { id = 1, name = "apple row", word = "zebra" },
          { id = 2, name = "berry row", word = "yacht" },
          { id = 3, name = "cedar row", word = "xenon" },
        }
        local function ids(items)
          return table.concat(vim.tbl_map(function(i) return i.id end, items), ",")
        end
        function _G.open_list(more)
          local opts = {
            engine = _G.ENGINE,
            title = "Things",
            items = _G.ITEMS,
            key = function(i) return i.id end,
            format = function(i) return { { i.name, "Comment" } } end,
            on_select = function(item, sel) log("select", item.id, ids(sel.marked), ids(sel.items)) end,
            on_cancel = function() log("cancel") end,
          }
          local handle, why = pick.list(vim.tbl_extend("force", opts, load("return " .. more)()))
          _G.H = handle
          return handle ~= nil, why
        end
        function _G.open_select(more)
          local opts = { engine = _G.ENGINE, prompt = "Which" }
          return pick.select({ "same", "same", "other" }, vim.tbl_extend("force", opts, load("return " .. more)()),
            function(item, idx) log("choice " .. tostring(item) .. " " .. tostring(idx)) end)
        end
      ]],
        root,
        dirs,
        name
      )
      eq(lua("return package.loaded['pickers'] == nil"), true, "pickers.nvim is not here")
      eq(lua("return { pick.serves(...) }", name), { true }, name .. " is served")

      -- the cursor row, a choice
      open("{ cursor_key = 2 }")
      eq(lua("return _G.OPENED"), true, name .. " opens")
      visible("berry row")
      visible(name == "fzf-lua" and "Things> " or "Things")
      eq(lua("return _G.shown():find('row%s+%d') == nil"), true, name .. ": its place is hidden")
      if engine.live then
        wait("the cursor row", "local c = H.current() return c ~= nil and c.id == 2")
      else
        eq(lua("return H.current() == nil and #H.marked() == 0"), true, name .. " cannot say")
      end
      on(2)
      eq(lua("return _G.shown():find('%d[.:]? ?berry') == nil"), true, name .. ": no row numbers")
      keys("<CR>")
      ended({ "select 2  2" }, "a choice ends once")
      eq(lua("return H.is_closed()"), true, name .. ": the handle knows")

      -- a dismissal
      open()
      visible("cedar row")
      keys("<C-c>")
      ended({ "cancel" }, "a dismissal ends once")

      -- a list without rows opens and is dismissed like any other
      open("{ items = {} }")
      eq(lua("return _G.OPENED"), true, name .. ": no rows")
      wait("an empty list", "return _G.floats() > 0")
      if engine.program then
        visible("Things> ") -- the window is there before its program is
      end
      vim.wait(300)
      keys("<CR>")
      vim.wait(100)
      if lua("return _G.floats()") > 0 then
        keys("<C-c>")
      end
      ended({ "cancel" }, "without rows there is nothing to choose")

      -- closing it is silent
      open()
      visible("cedar row")
      eq(lua("H.close() return H.is_closed()"), true, name .. ": closed at once")
      ended({}, "close() reports nothing")

      -- the matched text
      if engine.two_texts then
        open("{ text = function(i) return i.word end, query = 'xenon' }")
        visible("cedar row")
        gone("apple row")
        eq(lua("return _G.shown():find('zebra') == nil"), true, name .. ": only format is shown")
        keys("<CR>")
        ended({ "select 3  3" }, "the words are matched against text")
      else
        open("{ text = function(i) return i.word end, query = 'cedar' }")
        visible("cedar row")
        gone("apple row")
        keys("<CR>")
        ended({ "select 3  3" }, "the words are matched against what is shown")
      end

      -- marks, in the order of the list
      open("{ cursor_key = 2 }")
      visible("cedar row")
      on(2)
      keys("<Tab>")
      vim.wait(80)
      keys("<Tab>")
      if engine.live then
        wait("two marks", "return #H.marked() == 2")
      else
        vim.wait(200)
      end
      keys("<CR>")
      wait("marks end", "return #_G.LOG == 1")
      local ids = lua("return _G.LOG[1]"):match("^select %d (%d,%d) %d,%d$")
      ok(
        ids == "1,2" or ids == "2,3" or ids == "1,3",
        name .. ": two marked, in order: " .. tostring(ids)
      )
      -- one more key for it, where an action has <Tab>
      local tab =
        "actions = { t = { key = '<Tab>', fn = function(sel) log('tab', #sel.marked) end } }"
      open("{ cursor_key = 2, mark_key = '<C-e>', " .. tab .. " }")
      visible("cedar row")
      on(2)
      keys("<C-e>")
      vim.wait(80)
      keys("<C-e>")
      vim.wait(200)
      keys("<Tab>")
      ended({ "tab 2" }, "mark_key marks, <Tab> is the action")
      -- also on the key that opens a split in a list of files (snacks, fzf-lua)
      local places = "location = function(i) return { path = vim.uv.cwd() .. '/none' .. i.id } end"
      open("{ cursor_key = 2, mark_key = '<C-s>', " .. places .. ", " .. tab .. " }")
      visible("cedar row")
      on(2)
      keys("<C-s>")
      vim.wait(80)
      keys("<C-s>")
      vim.wait(200)
      keys("<Tab>")
      ended({ "tab 2" }, "mark_key on a key of a list of files")
      open("{ cursor_key = 1, marks = false }")
      visible("cedar row")
      vim.wait(150)
      keys("<Tab>")
      vim.wait(80)
      keys("<Tab>")
      vim.wait(150)
      keys("<CR>")
      wait("no marks", "return #_G.LOG == 1")
      eq(lua("return _G.LOG[1]:match('^select %d  %d$') ~= nil"), true, name .. ": marks = false")

      -- on_move: the row the list opens on, every other one after it, by a key or the typed words, without a preview
      open([[{ cursor_key = 2, on_move = function(i) log("move " .. i.id) end }]])
      visible("cedar row")
      on(2)
      local function moved(want, msg)
        wait(msg, "return _G.LOG[#_G.LOG] == ...", want)
      end
      moved("move 2", "on_move: the row it opens on")
      eq(lua("return _G.LOG"), { "move 2" }, "on_move: not the first row on the way there")
      keys("<Down>")
      wait("on_move: a key", "return _G.LOG[#_G.LOG] ~= 'move 2'")
      keys("<Up>")
      moved("move 2", "on_move: there and back")
      eq(#lua("return _G.LOG") >= 3, true, name .. ": on_move for each of them")
      keys("cedar")
      moved("move 3", "on_move: the typed words")
      for i, line in ipairs(lua("return _G.LOG")) do
        ok(i == 1 or line ~= lua("return _G.LOG[...]", i - 1), name .. ": never twice in a row")
      end
      keys("<CR>")
      wait("on_move: the choice", "return _G.LOG[#_G.LOG]:find('^select 3') ~= nil")
      vim.wait(300)
      ok(lua("return _G.LOG[#_G.LOG]"):find("^select 3"), name .. ": nothing after the end")

      -- nothing matches: nil, once, and the row of before again
      open([[{ on_move = function(i)
        if not H then log("no handle") end
        log("move " .. (i and i.id or "nil"))
      end }]])
      visible("cedar row")
      moved("move 1", "on_move: before words without a match")
      keys("zzqq")
      moved("move nil", "on_move: nothing matches")
      keys("x")
      vim.wait(500)
      eq(lua("return _G.LOG"), { "move 1", "move nil" }, name .. ": told once")
      keys("<BS><BS><BS><BS><BS>")
      moved("move 1", "on_move: the row is back")
      vim.wait(300)
      eq(lua("return _G.LOG"), { "move 1", "move nil", "move 1" }, name .. ": and told again")
      lua("H.close()")
      wait("on_move: closed", "return _G.floats() == 0")

      -- new rows open the list again: the first row, where some engines begin, is not told on the way to the cursor
      open([[{ cursor_key = 2, on_move = function(i) log("move " .. i.id) end }]])
      visible("cedar row")
      moved("move 2", "on_move: before new rows")
      lua([[H.set_items({
          { id = 7, name = "seven row" },
          { id = 2, name = "berry again row" },
          { id = 8, name = "eight times a row" },
        }, { cursor_key = 2 })]])
      visible("seven row")
      gone("apple row")
      on(2)
      vim.wait(300)
      eq(lua("return _G.LOG"), { "move 2" }, "on_move: new rows, the same item under the cursor")
      lua("H.close()")
      wait("on_move: closed", "return _G.floats() == 0")

      -- a list over an open one: the first is closed for it or waits behind it, and each of them ends once
      open(
        "{ on_cancel = function() log('first cancel') end, on_close = function() log('first close') end }"
      )
      visible("cedar row")
      lua([[
        _G.FIRST = _G.H
        _G.open_list("{ title = 'Second', items = { { id = 8, name = 'later row' }, { id = 9, name = 'last row' } } }")
      ]])
      visible("last row")
      if name ~= "snacks" then
        wait("the first list has ended", "return FIRST.is_closed()")
        gone("cedar row")
      end
      eq(lua("return H.is_closed()"), false, name .. ": the second list is open")
      if engine.program then
        vim.wait(300) -- the fzf of the first list ends a moment after its window
        eq(
          lua("return require('fzf-lua.utils').fzf_winobj() ~= nil"),
          true,
          name .. ": and the one fzf-lua knows as open"
        )
      end
      keys("<CR>")
      wait("the choice in the second list", "return vim.tbl_contains(_G.LOG, 'select 8  8')")
      if name == "snacks" then
        eq(lua("return _G.LOG"), { "select 8  8" }, "snacks: the first list waits behind it")
        vim.wait(300)
        keys("<Esc>") -- it is in Normal mode
        ended({ "select 8  8", "first close", "first cancel" }, "and ends once")
      else
        ended({ "first close", "first cancel", "select 8  8" }, "both lists end once")
      end
      eq(lua("return FIRST.is_closed() and H.is_closed()"), true, name .. ": both handles know")

      -- over a list of somebody else whose `on_close` raises
      if engine.program then
        lua([[
          _G.LOG = {}
          _G.told, _G.notify_was = {}, vim.notify
          vim.notify = function(text) table.insert(_G.told, text) end
          require("fzf-lua").fzf_exec({ "foreign row" }, {
            winopts = { on_close = function() error("foreign failure") end },
          })
        ]])
        visible("foreign row")
        open()
        visible("cedar row")
        lua("vim.notify = _G.notify_was")
        ok(
          lua("return table.concat(_G.told, '|')"):find("foreign failure", 1, true),
          name .. ": the failure of the other list is told"
        )
        keys("<Esc>")
        ended({ "cancel" }, "ours opens and ends all the same")
      end

      -- an action with a key closes the list and is its end
      open([[{ cursor_key = 2, actions = { go = { key = "<M-d>", fn = function(sel, h)
        log("action", sel.current.id, #sel.items, h.is_closed())
        h.set_items({})
      end } } }]])
      visible("berry row")
      on(2)
      keys("<M-d>")
      ended({ "action 2 1 true" }, "an action is the only end")

      -- set_items: open again in the same place, no end
      -- (with a query fzf sorts by how well a row matches: these are in that order already)
      open("{ query = 'row', cursor_key = 1 }")
      visible("cedar row")
      vim.wait(150)
      lua([[H.set_items({
          { id = 7, name = "seven row" },
          { id = 3, name = "cedar again row" },
          { id = 8, name = "eight times a row" },
        }, { cursor_key = 3 })]])
      visible("seven row")
      gone("apple row")
      on(2)
      eq(lua("return _G.LOG"), {}, name .. ": set_items is no end")
      keys("<CR>")
      ended({ "select 3  3" }, "the list that was opened again answers")
      lua("H.set_items(_G.ITEMS)")
      vim.wait(150)
      eq(lua("return _G.floats()"), 0, name .. ": set_items after the end opens nothing")
      if engine.live then
        open()
        visible("cedar row")
        keys("berry")
        wait("typed", "return _G.shown():find('apple', 1, true) == nil")
        lua("H.set_items(vim.list_slice(_G.ITEMS))")
        vim.wait(300)
        visible("berry row")
        eq(
          lua("return _G.shown():find('apple', 1, true) == nil"),
          true,
          name .. ": the typed words stay"
        )
        keys("<C-c>")
        ended({ "cancel" }, "a dismissal after set_items")
      end

      -- it does not open again: a dismissal, no other engine
      open()
      visible("cedar row")
      lua(engine.half)
      lua("vim.notify = function(m) _G.NOTE = m end H.set_items(vim.list_slice(_G.ITEMS))")
      ended({ "cancel" }, "a list that does not open again is dismissed")
      ok(lua("return _G.NOTE"):find("broken engine", 1, true), name .. ": and says why")

      -- an engine that opens and then fails: not served, nothing stays, nothing is called, nobody takes over
      lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a line', 'of the user' })")
      lua("vim.api.nvim_win_set_cursor(0, { 1, 2 })")
      open()
      eq(lua("return _G.OPENED"), false, name .. ": failed")
      ok(lua("return _G.WHY"):find("broken engine", 1, true), name .. ": the reason is the error")
      ended({}, "a failed opening calls nothing")
      open(("{ engine = { 'nope', %q, 'kit' } }"):format(name))
      eq(lua("return _G.OPENED"), false, name .. ": the kit does not take over")
      ok(
        lua("return _G.WHY"):find("nope: unknown engine; " .. name .. ": failed to open", 1, true),
        name
      )
      ended({}, "nor does it call anything")
      open("{}", "select")
      eq(lua("return _G.OPENED"), false, name .. ": select failed")
      ended({}, "select calls nothing")
      eq(lua("return vim.api.nvim_get_mode().mode"), "n", name .. ": back in Normal mode")
      eq(lua("return vim.api.nvim_win_get_cursor(0)"), { 1, 2 }, name .. ": where the cursor was")
      lua("_G.mend()")

      -- select: equal texts stay apart, the index is the item's
      open("{ initial_index = 2 }", "select")
      eq(lua("return _G.OPENED"), true, name .. ": select opens")
      visible("other")
      on(2)
      keys("<CR>")
      ended({ "choice same 2" }, "select answers with the index")
      open("{}", "select")
      visible("other")
      keys("<C-c>")
      ended({ "choice nil nil" }, "a dismissed select")

      -- the window behind: the place and the mode an end is told in, from Insert, Normal and Visual mode, before a
      -- character of two bytes and at the end of the line
      lua([[
        _G.WIN = vim.api.nvim_get_current_win()
        function _G.place()
          return vim.api.nvim_win_get_cursor(_G.WIN)[2] .. " " .. vim.fn.mode()
        end
        local function told(what)
          return function()
            log(what .. " " .. place())
            if _G.START then vim.cmd("startinsert") end
          end
        end
        vim.keymap.set({ "n", "i", "x" }, "<F5>", function()
          _G.LOG = {}
          _G.open_list("{}")
        end)
        local list = _G.open_list
        _G.open_list = function(more)
          if more ~= "{}" or not _G.BEHIND then return list(more) end
          _G.H = pick.list({
            engine = _G.ENGINE, title = "Things", items = { "apple row", "cedar row" },
            actions = { go = { key = "<M-d>", fn = told("key") } },
            on_select = told("choice"), on_cancel = told("cancel"),
          })
          return _G.H ~= nil
        end
        _G.BEHIND = true
      ]])
      ---@param mode "i"|"n"|"v"
      ---@param col integer
      local function behind(mode, col)
        keys("<C-\\><C-n>")
        lua(
          "vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'aüb cd' }) vim.api.nvim_win_set_cursor(0, { 1, ... })",
          col
        )
        if mode == "i" then
          keys(col == 6 and "A" or "i")
        elseif mode == "v" then
          keys("v")
        end
        local at = (mode == "i" and col == 6) and 7 or col
        wait("the start", "return place() == ...", at .. " " .. mode)
        keys("<F5>")
        visible("cedar row")
        vim.wait(150)
      end
      for _, mode in ipairs({ "i", "n", "v" }) do
        for _, col in ipairs({ 1, 4, 6 }) do
          local ways = { choice = "<CR>" }
          if col == 4 and mode ~= "v" then
            ways = { choice = "<CR>", key = "<M-d>", cancel = "<C-c>" }
          end
          for what, key in pairs(ways) do
            behind(mode, col)
            keys(key)
            -- from Insert mode telescope ends one to the left, as leaving that mode does; the two others keep the
            -- column (fzf-lua even the one behind the last character)
            local at = (name == "telescope" and mode == "i" and col < 6) and col - 1 or col
            if name == "fzf-lua" and mode == "i" and col == 6 then
              at = 7
            end
            ended({ ("%s %d n"):format(what, at) }, ("%s from %s at %d"):format(what, mode, col))
            eq(lua("return place()"), at .. " n", name .. ": and it stays there")
          end
        end
      end

      -- an Insert mode that is started in the answer goes on
      lua("_G.START = true")
      behind("n", 4)
      keys("<CR>")
      ended({ "choice 4 n" }, "an answer that starts Insert mode")
      keys("X")
      wait("typed into the text", "return vim.api.nvim_get_current_line() == 'aübX cd'")
      lua("_G.START = false")

      -- opened again more than once: nothing of the lists before stays, and the last one can be closed
      behind("n", 4)
      local floats = lua("return _G.floats()")
      for i = 1, 3 do
        lua("H.set_items({ 'apple row', 'cedar row', 'new row ' .. ... })", i)
        visible("new row " .. i)
        vim.wait(300)
        eq(lua("return _G.floats()"), floats, name .. ": one list after set_items " .. i)
      end
      if name == "fzf-lua" then
        eq(
          lua("return require('fzf-lua.utils').fzf_winobj() ~= nil"),
          true,
          "fzf-lua still knows the open list (its own keys, as the one for help, ask for it)"
        )
      end
      lua("H.close()")
      ended({}, "close() after set_items")
      wait("the place after close()", "return place() == '4 n'")
      lua("_G.BEHIND = false")

      -- the engine brings a list back that is over: a second answer is told, once, and only that
      lua([[
        _G.NOTES = {}
        vim.notify = function(m) table.insert(_G.NOTES, m) end
        function _G.resume()
          if _G.ENGINE == "telescope" then
            require("telescope.builtin").resume()
          elseif _G.ENGINE == "snacks" then
            require("snacks.picker").resume()
          else
            require("fzf-lua").resume()
          end
        end
      ]])
      ---@param op "list"|"select"
      ---@param first string
      ---@param want string
      ---@param second string
      ---@param notes integer
      local function brought_back(op, first, want, second, notes)
        local row = op == "list" and "cedar row" or "other"
        lua("_G.NOTES = {}")
        open(
          op == "list"
              and "{ cursor_key = 1, actions = { go = { key = '<M-d>', fn = function() log('action') end } } }"
            or "{}",
          op
        )
        visible(row)
        vim.wait(150)
        keys(first)
        ended({ want }, op .. ": the first answer")
        eq(lua("return _G.NOTES"), {}, name .. ": nothing is said about it")
        lua("_G.resume()")
        visible(row)
        vim.wait(300)
        keys(second)
        ended({ want }, op .. ": a list that is over answers no more")
        local said = lua("return _G.NOTES")
        eq(#said, notes, ("%s: %s, then %s: %s"):format(name, first, second, vim.inspect(said)))
        ok(notes == 0 or said[1]:find("answered already", 1, true), tostring(said[1]))
      end
      brought_back("list", "<CR>", "select 1  1", "<CR>", 1)
      brought_back("list", "<M-d>", "action", "<M-d>", 1)
      brought_back("list", "<C-c>", "cancel", "<CR>", 1)
      brought_back("list", "<CR>", "select 1  1", "<C-c>", 0)
      brought_back("select", "<CR>", "choice same 1", "<CR>", 1)
      lua("_G.NOTES = {}")
      open()
      visible("cedar row")
      lua("H.set_items({ { id = 9, name = 'nine row' } })")
      visible("nine row")
      vim.wait(300)
      keys("<CR>")
      ended({ "select 9  9" }, "the answer after set_items")
      open()
      visible("cedar row")
      vim.wait(150)
      lua("H.close()")
      ended({}, "closed by the caller")
      eq(lua("return _G.NOTES"), {}, name .. ": set_items and close() are no second answer")

      -- what the small adapters do not have
      open("{ preview = function() return { lines = { 'x' } } end }")
      eq(lua("return _G.OPENED"), false, name .. ": no preview")
      ended({}, "nothing opened for a preview")

      if name == "telescope" then
        -- a row (two cells, then the shown text) as long as the query is not marked as a match by fzy, a sorter users set
        lua(
          [[require("telescope.config").values.generic_sorter = require("telescope.sorters").get_fzy_sorter]]
        )
        open(
          "{ items = { { id = 1, name = 'abc', word = 'zebra' } }, text = function(i) return i.word end }"
        )
        visible("abc")
        keys("zebra")
        vim.wait(300)
        visible("abc")
        eq(
          lua([[
          local n = 0
          for _, w in ipairs(vim.api.nvim_list_wins()) do
            local buf = vim.api.nvim_win_get_buf(w)
            for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
              if m[4].hl_group == "TelescopeMatching" then n = n + 1 end
            end
          end
          return n
        ]]),
          0,
          "telescope: no marks in a text that does not match"
        )
        keys("<C-c>")
        ended({ "cancel" }, "telescope: dismissed")
      end
    end)
    -- it is over before the spec is: a Neovim that still runs holds its folder
    dofile(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/../support/stop_child.lua")(
      chan
    )
    vim.fn.jobwait({ chan }, 10000)
    vim.fn.delete(home, "rf")
    if not done then
      error(err, 0)
    end
  end

  local ci = engines.is_ci()
  local engine = ENGINES[name]
  local dirs, missing = {}, nil
  for _, plugin in ipairs(engine.plugins) do
    local dir = engines.find(root, plugin)
    dirs[#dirs + 1] = dir
    if not dir then
      missing = missing or (plugin .. " is not here")
    elseif ci then
      missing = missing or engines.other_commit(dir, plugin)
    end
  end
  if engine.program and vim.fn.executable(engine.program) ~= 1 then
    missing = missing or ("the program " .. engine.program .. " is not here")
  end
  if missing and not ci then
    H.skipped("pick engine " .. name, missing)
  elseif not missing then
    run(engine, dirs)
  end
  ok(
    not (ci and missing),
    ("the engine %s is required and there: %s"):format(name, missing or "yes")
  )
end
