---@diagnostic disable: need-check-nil
-- Three engines with about 40 steps each, run at the same time; every start of fzf takes 1 to 21 s under Windows
-- (one engine after the other was about 5 min there, 160 s of it fzf-lua):
-- @timeout case=480000 file=480000
-- TESTS/pick_location_real_spec.lua -- `location` of `lib.nvim.pick.list` on the real telescope.nvim, fzf-lua and
-- snacks.nvim: the preview, and the engines' own keys for a split, a tab and the quickfix list. An embedded Neovim with
-- an attached screen gets real keys, as in pick_engine_real_spec.lua; the same rules for an engine that is not there.

return function(H)
  local ok = H.ok
  ---H.eq, for tables by what is in them.
  local function eq(got, want, msg)
    if type(want) == "table" then
      got, want = vim.inspect(got), vim.inspect(want)
    end
    H.eq(got, want, msg)
  end
  local spec_dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
  local root = vim.fs.normalize(vim.fn.fnamemodify(spec_dir .. "..", ":p"))
  local engines = dofile(root .. "/TESTS/pick_engines.lua")

  local ENGINES = {
    telescope = {
      plugins = { "telescope.nvim", "plenary.nvim" },
      split = "<C-x>",
      quickfix = "<C-q>",
      own_key = [[require("telescope").setup({ defaults = { cache_picker = { num_pickers = 3 }, mappings = { i = {
        ["<M-z>"] = require("telescope.actions").select_vertical,
        ["<M-y>"] = require("telescope.actions").file_split,
        ["<M-l>"] = require("telescope.actions").smart_send_to_loclist + require("telescope.actions").open_loclist,
      } } } })]],
      resume = [[require("telescope.builtin").resume()]],
      dismiss = [[require("telescope.actions").close(vim.api.nvim_get_current_buf())]],
    },
    snacks = {
      plugins = { "snacks.nvim" },
      split = "<C-s>",
      quickfix = "<C-q>",
      own_key = [[require("snacks").setup({ picker = { win = { input = { keys = {
        ["<M-z>"] = { "vsplit", mode = { "i", "n" } },
        ["<M-y>"] = { "edit_split", mode = { "i", "n" } },
        ["<M-l>"] = { "loclist", mode = { "i", "n" } },
      } } } } })]],
      resume = [[require("snacks.picker").resume()]],
      dismiss = [[require("snacks.picker").get()[1]:close()]],
    },
    ["fzf-lua"] = {
      plugins = { "fzf-lua" },
      program = "fzf",
      split = "<C-s>",
      quickfix = "<M-q>",
      own_key = [[require("fzf-lua").setup({ actions = { files = {
        true,
        ["alt-z"] = require("fzf-lua.actions").file_vsplit,
        ["alt-y"] = { fn = require("fzf-lua.actions").file_split },
        ["alt-l"] = require("fzf-lua.actions").file_sel_to_ll,
      } } })]],
      -- fzf is gone when a key runs
      closes = true,
      -- its keys reach a process: a second one typed right after the first is read after the first has had its effect
      reads_late = true,
      -- a terminal with a Neovim and an fzf in it: see support/pick_engine_real.lua
      patience = 60000,
      resume = [[require("fzf-lua").resume()]],
    },
  }

  -- The engines run at the same time, each in its own Neovim and its own coroutine: a pause of one is when the others
  -- work, so the file takes about as long as the slowest engine alone instead of the sum of all three.

  ---Let `ms` pass. Inside `together` the other engines run meanwhile.
  ---@param ms integer
  local function pause(ms)
    coroutine.yield(ms)
  end

  ---Run `jobs` to their ends, whichever of them fails, then raise every failure.
  ---@param jobs fun()[]
  local function together(jobs)
    local todo, failures = {}, {}
    for i, job in ipairs(jobs) do
      todo[i] = { co = coroutine.create(job), due = 0 }
    end
    while #todo > 0 do
      for i = #todo, 1, -1 do
        local t = todo[i]
        if t.due <= vim.uv.hrtime() then
          local fine, ms = coroutine.resume(t.co)
          if not fine then
            failures[#failures + 1] = tostring(ms)
          end
          if coroutine.status(t.co) == "dead" then
            table.remove(todo, i)
          else
            t.due = vim.uv.hrtime() + ms * 1e6
          end
        end
      end
      if #todo > 0 then
        vim.wait(5)
      end
    end
    if #failures > 0 then
      error(table.concat(failures, "\n"), 0)
    end
  end

  ---@param name string
  ---@param engine table
  ---@param dirs string[]
  -- the last showings and ends of the list, with their times in ms
  local TRACE =
    [[return vim.inspect({ said = _G.SAID, trace = { unpack(_G.TRACE, math.max(1, #_G.TRACE - 7)) } })]]

  ---@param name string
  local function run(name, engine, dirs)
    local home = vim.fn.tempname()
    local env = {}
    for _, kind in ipairs({ "CONFIG", "DATA", "STATE", "CACHE" }) do
      env["XDG_" .. kind .. "_HOME"] = home .. "/" .. kind:lower()
      vim.fn.mkdir(env["XDG_" .. kind .. "_HOME"], "p")
    end
    env.FZF_DEFAULT_OPTS = ""
    local work = home .. "/work"
    vim.fn.mkdir(work, "p")
    work = (vim.uv or vim.loop).fs_realpath(work)
    for _, file in ipairs({ "a.lua", "$HOME.lua" }) do
      local lines = {}
      for i = 1, 120 do
        lines[i] = ("local v%d = %q -- %s"):format(i, "text " .. i, file)
      end
      vim.fn.writefile(lines, work .. "/" .. file)
    end
    local chan = vim.fn.jobstart(
      { vim.v.progpath, "--embed", "--clean", "-n", "-i", "NONE" },
      { rpc = true, env = env, cwd = work }
    )
    assert(chan > 0, "could not start an embedded Neovim: " .. tostring(chan))

    local function lua(code, ...)
      return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
    end
    local function keys(k)
      vim.rpcrequest(chan, "nvim_input", k)
    end
    local function wait(what, code, ...)
      local args = vim.F.pack_len(...)
      local ends = vim.uv.hrtime() + (engine.patience or 5000) * 1e6
      local there = lua(code, vim.F.unpack_len(args)) == true
      while not there and vim.uv.hrtime() < ends do
        pause(20)
        there = lua(code, vim.F.unpack_len(args)) == true
      end
      if not there then
        error(
          ("%s: %s; state %s; screen:\n%s"):format(
            name,
            what,
            lua("return vim.inspect(_G.state())"),
            lua("return _G.shown()")
          )
            .. (engine.program and dofile(root .. "/TESTS/support/pick_red.lua")(lua) or ""),
          0
        )
      end
    end
    ---@param more? string
    ---@param row? string
    local function open(more, row)
      lua("_G.reset() _G.open_list(...)", more or "{}")
      wait("the list", "return _G.shown():find(..., 1, true) ~= nil", row or "gone row")
      if engine.program then
        wait("fzf has read its list", "return not _G.reading()")
      end
      pause(200)
    end
    ---The list is over, and that is how.
    ---@param want { log: string[], wins: integer, tabs?: integer, at?: any }
    ---@param msg string
    local function ended(want, msg)
      wait(msg .. ": the end", "return #_G.LOG >= 1 and _G.floats() == 0")
      pause(150)
      local got = lua("return _G.state()")
      eq({
        log = got.log,
        wins = got.wins,
        tabs = got.tabs,
        at = got.at,
        mode = got.mode,
      }, {
        log = want.log,
        wins = want.wins,
        tabs = want.tabs or 1,
        at = want.at,
        mode = "n",
      }, name .. ": " .. msg)
    end

    local done, err = pcall(function()
      vim.rpcrequest(chan, "nvim_ui_attach", 160, 40, { rgb = true })
      lua(
        [[
        local root, dirs, engine, work = ...
        for _, dir in ipairs(dirs) do vim.opt.rtp:append(dir) end
        vim.opt.rtp:prepend(root)
        vim.o.swapfile = false
        _G.pick, _G.ENGINE = require("lib.nvim.pick"), engine
        vim.notify = function(m) table.insert(_G.SAID, m) end
        -- nothing may look at the other computer
        local function guard(tbl, key)
          local real = tbl[key]
          tbl[key] = function(path, ...)
            if type(path) == "string" and path:find("nowhere-host", 1, true) then
              table.insert(_G.LOOKED, key)
              return nil
            end
            return real(path, ...)
          end
        end
        guard(vim.uv, "fs_stat")
        guard(vim.uv, "fs_open")
        guard(vim.uv, "fs_realpath")
        guard(io, "open")
        for _, key in ipairs({ "filereadable", "readfile", "isdirectory", "bufadd", "getftype" }) do
          guard(vim.fn, key)
        end
        require("lib.nvim.ui.dialog").yesno = function(question, _, cb)
          table.insert(_G.ASKED, question)
          _G.ANSWER = cb
        end
        function _G.log(text) table.insert(_G.LOG, text) end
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
            if vim.api.nvim_win_get_config(w).relative ~= "" then
              vim.list_extend(out, vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false))
            end
          end
          return table.concat(out, "\n")
        end
        function _G.state()
          local cur = vim.api.nvim_win_get_cursor(0)
          local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t")
          return {
            log = _G.LOG, said = _G.SAID, looked = _G.LOOKED, asked = #_G.ASKED,
            wins = #vim.tbl_filter(function(w)
              return vim.api.nvim_win_get_config(w).relative == ""
            end, vim.api.nvim_list_wins()),
            tabs = #vim.api.nvim_list_tabpages(),
            at = vim.bo.buftype == "quickfix" and "quickfix " .. cur[1] or ("%s %d %d"):format(name, cur[1], cur[2]),
            mode = vim.api.nvim_get_mode().mode,
          }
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
        ---The window that shows a line of a file: its text at the cursor, and whether it is coloured.
        function _G.preview(part)
          for _, w in ipairs(vim.api.nvim_list_wins()) do
            local buf = vim.api.nvim_win_get_buf(w)
            if vim.api.nvim_win_get_config(w).relative ~= "" then
              local at = vim.api.nvim_win_get_cursor(w)[1]
              local line = vim.api.nvim_buf_get_lines(buf, at - 1, at, false)[1] or ""
              if line:find(part, 1, true) then
                return {
                  at = at,
                  colour = vim.treesitter.highlighter.active[buf] ~= nil or vim.bo[buf].syntax == "lua",
                  seen = vim.api.nvim_win_call(w, function()
                    return vim.fn.line("w0") <= at and at <= vim.fn.line("w$")
                  end),
                  names = vim.tbl_filter(function(b)
                    return vim.api.nvim_buf_get_name(b):find("a.lua", 1, true) ~= nil
                  end, vim.api.nvim_list_bufs()),
                }
              end
            end
          end
          return nil
        end
        _G.TRACE = {}
        function _G.reset()
          _G.LOG, _G.SAID, _G.ASKED, _G.LOOKED, _G.ANSWER = {}, {}, {}, {}, nil
          vim.cmd("silent! tabonly! | silent! only! | enew! | silent! %bwipeout!")
          vim.fn.setqflist({}, "r")
        end
        _G.ITEMS = {
          { id = 1, name = "first row", place = { file = "a.lua", lnum = 90, col = 7 } },
          { id = 2, name = "money row", place = { file = work .. "/$HOME.lua", lnum = 5 } },
          { id = 3, name = "far row", place = { file = "//nowhere-host/share/a.lua", lnum = 2 } },
          { id = 4, name = "gone row", place = { file = "none.lua" } },
          { id = 5, name = "plain row" },
        }
        function _G.open_list(more)
          local opts = {
            engine = _G.ENGINE,
            title = "Places",
            items = _G.ITEMS,
            key = function(i) return i.id end,
            format = function(i) return i.name end,
            location = function(i) return i.place end,
            on_select = function(item) log("select " .. item.id) end,
            on_cancel = function(how) log("cancel " .. tostring(how)) end,
          }
          local handle, why = pick.list(vim.tbl_extend("force", opts, load("return " .. more)()))
          _G.H = handle
          assert(handle, why)
        end
        _G.reset()
      ]],
        root,
        dirs,
        name,
        work
      )
      lua(engine.own_key)

      -- the preview: the line, in colours, without a buffer for the file
      open("{ cursor_key = 1 }")
      wait("the place of the first row", [[return _G.preview("local v90 ") ~= nil]])
      pause(100)
      local seen = lua([[return _G.preview("local v90 ")]])
      eq(seen, { at = 90, colour = true, names = {}, seen = true }, name .. ": the preview")
      eq(
        lua("return _G.shown():find('a.lua:', 1, true) == nil"),
        true,
        name .. ": rows show their format"
      )
      keys("<CR>")
      ended({ log = { "select 1" }, wins = 1, at = " 1 0" }, "<CR> is on_select")

      open("{ cursor_key = 2 }")
      wait("a name with a $", [[return _G.shown():find("-- $HOME.lua", 1, true) ~= nil]])
      keys("<C-c>")
      ended({ log = { "cancel nil" }, wins = 1, at = " 1 0" }, "a dismissal")

      for id, part in pairs({ [4] = "(not there)", [5] = "(no file)" }) do
        open(("{ cursor_key = %d }"):format(id))
        wait("why there is no preview", "return _G.shown():find(..., 1, true) ~= nil", part)
        keys("<C-c>")
        ended({ log = { "cancel nil" }, wins = 1, at = " 1 0" }, "a dismissal")
      end

      -- another computer: the cursor on the row looks at nothing, a key asks
      open("{ cursor_key = 3 }")
      wait(
        "that it is elsewhere",
        [[return _G.shown():find("On another computer: nowhere-host", 1, true) ~= nil]]
      )
      eq(lua("return _G.LOOKED"), {}, name .. ": nothing was looked at")
      keys("<C-v>")
      ended({ log = { "cancel vsplit" }, wins = 1, at = " 1 0" }, "a split on another computer")
      eq(
        lua("return { #_G.ASKED, #_G.LOOKED }"),
        { 1, 0 },
        name .. ": asked, and nothing looked at"
      )
      lua("_G.ANSWER(false)")
      eq(lua("return { _G.state().wins, #_G.LOOKED }"), { 1, 0 }, name .. ": no")

      -- the keys for a split and a tab
      for key, want in pairs({
        [engine.split] = { log = { "cancel split" }, wins = 2, at = "a.lua 90 6" },
        ["<C-v>"] = { log = { "cancel vsplit" }, wins = 2, at = "a.lua 90 6" },
        ["<C-t>"] = { log = { "cancel tab" }, wins = 2, tabs = 2, at = "a.lua 90 6" },
        -- on other keys of the user
        ["<M-z>"] = { log = { "cancel vsplit" }, wins = 2, at = "a.lua 90 6" },
        ["<M-y>"] = { log = { "cancel split" }, wins = 2, at = "a.lua 90 6" },
      }) do
        open("{ cursor_key = 1 }")
        keys(key)
        ended(want, key)
        eq(lua("return _G.SAID"), {}, name .. ": without a word")
      end
      open("{ cursor_key = 2 }")
      keys("<C-v>")
      ended({ log = { "cancel vsplit" }, wins = 2, at = "$HOME.lua 5 0" }, "a name with a $")

      -- a key of the caller is the caller's
      open(
        [[{ cursor_key = 1, actions = { mine = { key = "<C-v>", fn = function() log("action") end } } }]]
      )
      keys("<C-v>")
      ended({ log = { "action" }, wins = 1, at = " 1 0" }, "a key of the caller")

      -- nothing to open
      for id, why in pairs({ [4] = "not there", [5] = "no file" }) do
        open(("{ cursor_key = %d }"):format(id))
        keys("<C-v>")
        wait("the reason", "return #_G.SAID >= 1")
        ok(lua("return _G.SAID[1]"):find(why, 1, true), name .. ": " .. why)
        if not engine.closes then
          pause(100)
          eq(lua("return { #_G.LOG, _G.floats() > 0 }"), { 0, true }, name .. ": the list stays")
          keys("<C-c>")
        end
        ended({ log = { "cancel nil" }, wins = 1, at = " 1 0" }, "nothing opened: " .. why)
      end

      -- the quickfix list
      local function list(which)
        return lua(
          [[
          local loc = ...
          local l = loc and vim.fn.getloclist(0, { items = 1, title = 1 }) or vim.fn.getqflist({ items = 1, title = 1 })
          return {
            title = l.title,
            items = vim.tbl_map(function(e)
              return ("%s:%d:%d:%s"):format(vim.fn.fnamemodify(vim.api.nvim_buf_get_name(e.bufnr), ":t"), e.lnum, e.col, e.text)
            end, l.items),
          }
        ]],
          which
        )
      end
      local first, money = "a.lua:90:7:first row", "$HOME.lua:5:1:money row"
      open("{ cursor_key = 1 }")
      if engine.closes then
        keys("<Tab><Tab>")
        pause(200)
      end
      keys(engine.quickfix)
      ended({ log = { "cancel quickfix" }, wins = 2, at = "quickfix 1" }, "the quickfix list")
      eq(list().items, { first, money }, name)
      ok(list().title:find("Places", 1, true), name .. ": its title")
      if not engine.closes then
        eq(
          lua("return _G.SAID[1]"),
          "lib.nvim.pick: not in the quickfix list: 1 no file, 1 on another computer, 1 not there"
        )
        open()
        keys("money")
        wait("filtered", "return _G.shown():find('first row', 1, true) == nil")
        pause(150)
        keys(engine.quickfix)
        ended(
          { log = { "cancel quickfix" }, wins = 2, at = "quickfix 1" },
          "what the words have left"
        )
        eq(list().items, { money }, name .. ": filtered")
      end
      eq(#lua("return _G.LOOKED"), 0, name .. ": nothing looked at the other computer")
      open("{ cursor_key = 1 }")
      keys("<M-l>")
      ended({ log = { "cancel loclist" }, wins = 2, at = "quickfix 1" }, "the location list")
      eq(list(true).items[1], first)
      eq(list().items, {}, name .. ": and not the quickfix list")

      -- no row for it: the quickfix list is neither changed nor shown
      lua(
        [[_G.KEEP = function() vim.fn.setqflist({}, "r", { title = "kept", items = { { filename = "a.lua", lnum = 1 } } }) end]]
      )
      open("{ items = { _G.ITEMS[4], _G.ITEMS[5] } }")
      lua("_G.KEEP()")
      keys(engine.quickfix)
      wait("the reason", "return #_G.SAID >= 1")
      ok(lua("return _G.SAID[1]"):find("nothing to put in the quickfix list", 1, true), name)
      if not engine.closes then
        pause(100)
        eq(
          lua("return { #_G.LOG, _G.floats() > 0, _G.state().wins }"),
          { 0, true, 1 },
          name .. ": the list stays"
        )
        keys("<C-c>")
      end
      ended({ log = { "cancel nil" }, wins = 1, at = " 1 0" }, "nothing for the quickfix list")
      eq(list().title, "kept", name)

      -- without `location`: nothing is opened that is named like a row, nothing is listed that is no file
      for key, does in pairs({
        [engine.split] = { telescope = "no file", snacks = "select" },
        ["<C-v>"] = { telescope = "no file", snacks = "select" },
        ["<C-t>"] = { telescope = "no file", snacks = "select" },
        ["<M-z>"] = { telescope = "no file", snacks = "select" },
        ["<M-y>"] = { telescope = "no file", snacks = "select" },
        ["<M-l>"] = {
          telescope = "nothing to put in the location",
          snacks = "nothing to put in the location",
        },
        [engine.quickfix] = {
          telescope = "nothing to put in the quickfix",
          snacks = "nothing to put in the quickfix",
        },
      }) do
        open("{ location = false, cursor_key = 1 }")
        lua("_G.KEEP()")
        keys(key)
        if does[name] == "select" then
          ended({ log = { "select 1" }, wins = 1, at = " 1 0" }, "without location: " .. key)
        else
          if does[name] then
            wait("the reason for " .. key, "return #_G.SAID >= 1")
            ok(lua("return _G.SAID[1]"):find(does[name], 1, true), lua("return _G.SAID[1]"))
          end
          pause(200)
          eq(
            lua("return { #_G.LOG, _G.floats() > 0, _G.state().wins, #_G.SAID }"),
            { 0, true, 1, does[name] and 1 or 0 },
            name .. ": the list stays after " .. key
          )
          keys("<C-c>")
          ended({ log = { "cancel nil" }, wins = 1, at = " 1 0" }, "without location: " .. key)
        end
        eq(list().title, "kept", name .. ": the quickfix list after " .. key)
      end

      -- brought back by its engine: every showing answers once
      local function back()
        lua("_G.SAID = {}")
        lua(engine.resume)
        wait("the list again", "return _G.shown():find('gone row', 1, true) ~= nil")
        if engine.program then
          wait("fzf has read its list again", "return not _G.reading()")
        end
        pause(300)
      end
      ---@param log string[]
      ---@param msg string
      local function round(log, msg)
        wait(msg .. ": the end", "return #_G.LOG >= ... and _G.floats() == 0", #log)
        pause(150)
        eq(lua("return _G.LOG"), log, name .. ": " .. msg)
      end
      open("{ cursor_key = 1 }")
      keys("<C-v>")
      ended({ log = { "cancel vsplit" }, wins = 2, at = "a.lua 90 6" }, "the first hit")
      lua("vim.cmd.cd('/')")
      back()
      keys("<C-v>")
      round({ "cancel vsplit", "cancel vsplit" }, "the second hit")
      eq(
        lua("return { _G.state().at, _G.state().wins, #_G.SAID }"),
        { "a.lua 90 6", 3, 0 },
        name .. ": from the directory the list was opened in"
      )
      back()
      keys("<C-c>")
      round({ "cancel vsplit", "cancel vsplit", "cancel nil" }, "a dismissal")
      back()
      keys("<CR>")
      round({ "cancel vsplit", "cancel vsplit", "cancel nil", "select 1" }, "after a dismissal")
      eq(lua("return _G.SAID"), {}, name .. ": without a word")
      back()
      keys("<CR><CR>")
      -- Wait for the end of this round, not for a fixed while: a list that is still on the screen would be taken
      -- for the one `back()` brings. The wait after it gives a second run the time to show itself.
      round(
        { "cancel vsplit", "cancel vsplit", "cancel nil", "select 1", "select 1" },
        "twice in one round"
      )
      -- The second <CR> is read once the first has had its effect, on a busy machine long after. Nothing may go on
      -- before that: it would choose in the list `back()` brings, or its message would count for that list.
      if engine.reads_late then
        wait("twice: the second <CR> is answered", "return #_G.SAID >= 1")
      end
      pause(300)
      eq(#lua("return _G.LOG"), 5, name .. ": twice in one round is once")
      lua("vim.cmd.cd(...)", work)

      -- the handle is that of the list on the screen
      back()
      eq(lua("return _G.H.is_closed()"), false, name .. ": open again " .. lua(TRACE))
      lua("_G.H.close()")
      round({ "cancel vsplit", "cancel vsplit", "cancel nil", "select 1", "select 1" }, "close()")
      eq(
        lua("return { _G.H.is_closed(), #_G.SAID }"),
        { true, 0 },
        name .. ": closed " .. lua(TRACE)
      )

      if engine.dismiss then
        open("{ cursor_key = 1 }")
        lua(engine.dismiss .. " " .. engine.resume)
        wait("the list again", "return _G.shown():find('gone row', 1, true) ~= nil")
        wait("the dismissal", "return #_G.LOG == 1")
        pause(200)
        keys("<CR>")
        round({ "cancel nil", "select 1" }, "dismissed and brought back in one step")
      end

      ---@param key string
      ---@param why string
      local function over(key, why)
        local before = lua("return { #_G.LOG, _G.state().wins }")
        back()
        keys(key)
        wait("told: " .. why .. " after " .. key, "return #_G.SAID >= 1")
        ok(lua("return _G.SAID[1]"):find(why, 1, true), name .. ": " .. lua("return _G.SAID[1]"))
        if key ~= "<CR>" and not engine.closes then
          keys("<C-c>") -- a key that opened nothing leaves the list where it is
        end
        wait("the list is gone", "return _G.floats() == 0")
        pause(100)
        eq(lua("return { #_G.LOG, _G.state().wins }"), before, name .. ": nothing done, " .. why)
      end

      open("{ cursor_key = 3 }")
      keys("<C-v>")
      ended({ log = { "cancel vsplit" }, wins = 1, at = " 1 0" }, "on another computer")
      lua("_G.ANSWER(false)")
      back()
      keys("<C-v>")
      round({ "cancel vsplit", "cancel vsplit" }, "on another computer, again")
      eq(lua("return { #_G.ASKED, #_G.LOOKED }"), { 2, 0 }, name .. ": asked each time")
      lua("_G.ANSWER(false)")

      open("{ cursor_key = 1, on_select = function(item) log('one') _G.H.close() end }")
      keys("<CR>")
      ended({ log = { "one" }, wins = 1, at = " 1 0" }, "a caller that takes one answer")
      over("<CR>", "answered already")

      open("{ location = false, cursor_key = 1 }")
      keys("<CR>")
      ended({ log = { "select 1" }, wins = 1, at = " 1 0" }, "answered, without location")
      over("<CR>", "answered already")

      lua("_G.reset() vim.cmd('new') _G.open_list('{ cursor_key = 1 }')")
      wait("the list", "return _G.shown():find('gone row', 1, true) ~= nil")
      pause(200)
      keys("<CR>")
      ended({ log = { "select 1" }, wins = 2, at = " 1 0" }, "answered in a window")
      lua("vim.cmd('close')")
      over("<CR>", "the window this list was opened from is closed")
      over("<C-v>", "the window this list was opened from is closed")

      open("{ cursor_key = 1 }")
      lua("_G.H.set_items({ _G.ITEMS[2], _G.ITEMS[4] })")
      wait(
        "the new rows",
        "return _G.shown():find('first row', 1, true) == nil and _G.floats() > 0"
      )
      pause(300)
      keys("<CR>")
      wait("the end after set_items", "return #_G.LOG >= 1 and _G.floats() == 0")
      if name == "telescope" then
        -- it keeps the replaced list, too
        lua([[_G.SAID = {} require("telescope.builtin").resume({ cache_index = 2 })]])
        wait("the replaced list", "return _G.shown():find('first row', 1, true) ~= nil")
        pause(300)
        keys("<CR>")
        wait("the end of it", "return _G.floats() == 0")
        pause(150)
        eq(#lua("return _G.LOG"), 1, "a list that was replaced stays over")
      end
    end)
    dofile(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/support/stop_child.lua")(chan)
    vim.fn.delete(home, "rf")
    if not done then
      error(err, 0)
    end
  end

  local ci, absent, jobs = engines.is_ci(), {}, {}
  for _, name in ipairs({ "telescope", "snacks", "fzf-lua" }) do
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
    if missing and ci then
      absent[#absent + 1] = ("%s (%s)"):format(name, missing)
    elseif missing then
      H.skipped("pick location " .. name, missing)
    else
      jobs[#jobs + 1] = function()
        run(name, engine, dirs)
      end
    end
  end
  together(jobs)
  ok(#absent == 0, "under CI every engine is there: " .. table.concat(absent, "; "))
end
