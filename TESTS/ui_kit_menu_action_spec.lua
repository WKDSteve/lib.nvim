---@diagnostic disable: need-check-nil
-- TESTS/ui_kit_menu_action_spec.lua -- lib.nvim.ui.kit.menu: when a picked action runs.
--
-- Neovim reports the way back into the window under the menu as a `CursorMoved` on the next pass of its main loop. The
-- action comes after that report and before the keys typed after the pick, exactly once. A headless run has no main
-- loop, so an embedded Neovim with an attached screen gets real keys; the last part checks the timer without one.

return function(H)
  local eq = H.eq

  local spec_dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
  local root = vim.fs.normalize(vim.fn.fnamemodify(spec_dir .. "..", ":p"))
  local chan = vim.fn.jobstart(
    { vim.v.progpath, "--embed", "--clean", "-n", "-i", "NONE" },
    { rpc = true }
  )
  assert(chan > 0, "could not start an embedded Neovim: " .. tostring(chan))

  local function lua(code, ...)
    return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
  end

  ---@param expr string
  ---@param what string
  local function wait_for(expr, what)
    vim.wait(3000, function()
      return lua("return " .. expr)
    end, 5)
    eq(lua("return " .. expr), true, what)
  end

  ---Let everything run that waits: the timer of the menu and the keys behind it.
  local function settle()
    lua("_G.idle = false; vim.defer_fn(function() _G.idle = true end, 80)")
    wait_for("_G.idle", "the child goes on")
  end

  ---Open a menu whose first entry runs `action`, pick it with `keys`, and give the log.
  ---@param action string Lua
  ---@param keys string what is typed in one go; begins with the pick
  ---@param opts? { flash?: boolean, before?: string, on_close?: string, on_pick?: string, character?: string, more?: string }
  ---@return string
  local function pick(action, keys, opts)
    opts = opts or {}
    lua([[
      vim.cmd("silent! only! | enew! | set clipboard=")
      local lines = {}
      for i = 1, 20 do lines[i] = "line " .. i end
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      vim.api.nvim_win_set_cursor(0, { 5, 0 })
      vim.fn.setreg("a", "")
      vim.v.errmsg = ""
      _G.log, _G.win = {}, nil
    ]])
    lua(
      [[
        local action, flash, on_close = ...
        _G.open = function()
          local surf = require("lib.nvim.ui.kit.menu").open({
            items = { { name = "Go", cmd = assert(loadstring(action, "=the_action")) } },
            flash_on_select = flash,
            flash_ms = 60,
          })
          surf:on_close(function()
            table.insert(_G.log, "closed")
            assert(loadstring(on_close))()
          end)
        end
      ]],
      action,
      opts.flash == true,
      opts.on_close or ""
    )
    vim.rpcrequest(chan, "nvim_input", (opts.before or "") .. "<F2>")
    wait_for("require('lib.nvim.ui.kit.menu').is_open()", "the menu is open")
    vim.rpcrequest(chan, "nvim_input", keys)
    if opts.on_pick then -- while the row is lit
      lua(opts.on_pick)
    end
    if opts.character then -- a key that waits for it answers no request, so nothing can be asked before
      vim.wait(120)
      vim.rpcrequest(chan, "nvim_input", opts.character)
    end
    wait_for("not require('lib.nvim.ui.kit.menu').is_open()", "the menu is closed")
    settle()
    if opts.more then
      vim.rpcrequest(chan, "nvim_input", opts.more)
      settle()
    end
    return table.concat(lua("return _G.log"), " ")
  end

  local NOTE = "table.insert(_G.log, 'line ' .. vim.fn.line('.') .. ' ' .. vim.fn.mode()) "
  local FLOAT = NOTE
    .. "local _, w = vim.lsp.util.open_floating_preview({ 'text' }, '', { focusable = false }) _G.win = w"
  local STANDS = "return _G.win ~= nil and vim.api.nvim_win_is_valid(_G.win)"

  local done, err = pcall(function()
    vim.rpcrequest(chan, "nvim_eval", "1")
    vim.rpcrequest(chan, "nvim_ui_attach", 60, 24, {})
    lua("vim.opt.rtp:append(...)", root)
    lua("vim.o.messagesopt = 'wait:0,history:500'") -- an error must not wait for <CR>
    lua("vim.keymap.set({ 'n', 'x', 'i' }, '<F2>', function() _G.open() end)")

    for _, flash in ipairs({ false, true }) do
      local tag = flash and " (lit row)" or ""

      -- ── a window the action opens ────────────────────────────────────────
      eq(pick(FLOAT, "<CR>", { flash = flash }), "closed line 5 n", "after the menu closed" .. tag)
      eq(lua(STANDS), true, "the window stands" .. tag)
      vim.rpcrequest(chan, "nvim_input", "j")
      settle()
      eq(lua(STANDS), false, "... until the cursor moves" .. tag)

      eq(
        pick("vim.schedule(function() " .. FLOAT .. " end)", "<CR>", { flash = flash }),
        "closed line 5 n",
        "scheduled" .. tag
      )
      eq(lua(STANDS), true, "a window the action schedules stands, too" .. tag)

      -- ── a key that arrives with the closing ──────────────────────────────
      ---@param keys string
      ---@return string
      local function late(keys)
        return pick(
          NOTE,
          "<CR>",
          { flash = flash, on_close = ("vim.api.nvim_input(%q)"):format(keys) }
        )
      end
      eq(late("j"), "closed line 5 n", "j comes after the action" .. tag)
      eq(lua("return vim.fn.line('.')"), 6, "... and does move" .. tag)
      eq(late("dd"), "closed line 5 n", "dd comes after the action" .. tag)
      eq(lua("return vim.fn.getline(5)"), "line 6", "... and does delete" .. tag)
      eq(late("ifoo<Esc>"), "closed line 5 n", "text comes after the action" .. tag)
      eq(lua("return vim.fn.getline(5)"), "fooline 5", "... and is typed" .. tag)
      eq(late(":let g:typed = 7<CR>"), "closed line 5 n", "a command comes after the action" .. tag)
      eq(lua("return vim.g.typed"), 7, "... and runs as typed" .. tag)

      -- ── an error names its place ─────────────────────────────────────────
      eq(pick(NOTE .. "error('boom')", "<CR>", { flash = flash }), "closed line 5 n", "once" .. tag)
      local message = lua("return vim.fn.execute('messages')")
      eq(message:find("the_action:1: boom", 1, true) ~= nil, true, "the error is reported" .. tag)
      lua("vim.cmd('messages clear')")
    end

    eq(pick(NOTE, "<CR>j"), "closed line 5 n", "typed in one go with the pick")
    eq(lua("return vim.fn.line('.')"), 6, "... the key works in the window")

    -- ── half a command is typed while the row is lit: at once, as ever ─────
    eq(pick(NOTE, "<CR>:", { flash = true }), "closed line 5 c", "an open command line")
    eq(lua("return vim.fn.getcmdline()"), "", "... gets no text")
    vim.rpcrequest(chan, "nvim_input", "<Esc>")
    settle()
    eq(pick(NOTE, '<CR>"a', { flash = true, more = "yy" }), "closed line 5 n", "a named register")
    eq(lua("return vim.fn.getreg('a')"), "line 5\n", "... is still the one of the next command")
    eq(
      pick(NOTE, "<CR>f", { flash = true, character = "5" }),
      "closed line 5 n",
      "f waits for its character"
    )
    eq(lua("return vim.api.nvim_buf_line_count(0)"), 20, "... and nothing else is typed")
    eq(lua("return vim.v.errmsg"), "", "... without an error")

    -- ── a macro ────────────────────────────────────────────────────────────
    eq(pick(NOTE, "<CR>", { before = "qa", more = "jq" }), "closed line 5 n", "while recording")
    eq(
      lua("return vim.fn.keytrans(vim.fn.getreg('a'))"),
      "<F2><CR>j",
      "the macro holds the keys alone"
    )
    lua("vim.fn.setreg('b', vim.keycode('<F2><CR>jjx'), 'c') _G.log = {}")
    lua("vim.api.nvim_win_set_cursor(0, { 5, 0 }) vim.api.nvim_input('@b')")
    settle()
    eq(lua("return table.concat(_G.log, ' ')"), "closed line 5 n", "played: before its next keys")
    eq(lua("return vim.fn.getline(7)"), "ine 7", "... which all come")

    -- ── exactly once ───────────────────────────────────────────────────────
    eq(
      pick(NOTE, "<CR>", { on_close = "vim.schedule(function() vim.uv.sleep(90) end)" }),
      "closed line 5 n",
      "call and timer due together"
    )
    -- an error in someone's autocmd empties the typeahead, the timer steps in
    lua(
      [[vim.api.nvim_create_autocmd("CursorMoved", { once = true, callback = function() error("x") end })]]
    )
    eq(pick(NOTE, "<CR>"), "closed line 5 n", "the typeahead was emptied")
    lua("require('lib.nvim.ui.kit.after_close')._run_waiting(1)")
    eq(lua("return #_G.log"), 2, "a call that comes too late does nothing")

    -- ── a second pick before the first action ran ──────────────────────────
    -- Each notes its name, the order the picks were made in; what is typed next still comes last.
    local TWICE = [[
      local first = ...
      vim.cmd("silent! only! | enew!")
      _G.log = {}
      local menu, chooser = require("lib.nvim.ui.kit.menu"), require("lib.nvim.ui.kit.chooser")
      for _, name in ipairs({ "A", "B" }) do
        menu.open({
          items = { { name = name, cmd = function()
            table.insert(_G.log, name)
            if name == "A" then assert(loadstring(first))() end
          end } },
          flash_on_select = false,
        })
        chooser.submit()
      end
      vim.api.nvim_input(":lua table.insert(_G.log, 'typed')<CR>")
    ]]
    lua(TWICE, "")
    settle()
    eq(lua("return table.concat(_G.log, ' ')"), "A B typed", "both run, in the order of the picks")
    lua(TWICE, "vim.cmd.new()")
    settle()
    eq(lua("return table.concat(_G.log, ' ')"), "A B typed", "... also when A opens a window")
    lua(TWICE, "error('boom')")
    settle()
    local runs = lua("return _G.log")
    table.sort(runs)
    eq(table.concat(runs, " "), "A B typed", "... and when A fails")

    -- ── something else took the focus between closing and action ───────────
    lua([[
      _G.warned = {}
      vim.notify = function(msg, level)
        if level == vim.log.levels.WARN then table.insert(_G.warned, msg) end
      end
    ]])
    ---The warnings since the last call.
    local function warned()
      local list = lua("local w = _G.warned; _G.warned = {}; return w")
      return table.concat(list, "|")
    end
    local STEAL = [[vim.api.nvim_create_autocmd("CursorMoved", { once = true, command = "new" })]]
    local WARNING = "[lib.nvim.ui.kit.menu] not run, the focus changed: Go"
    for _, flash in ipairs({ false, true }) do
      eq(pick(NOTE, "<CR>", { on_close = STEAL, flash = flash }), "closed", "the pick is dropped")
      eq(warned(), WARNING, "... with one warning")
    end
    -- the typeahead is emptied, so it is the timer that finds the other window
    eq(
      pick(NOTE, "<CR>", {
        on_close = [[vim.api.nvim_create_autocmd("CursorMoved", { once = true, callback = function()
          vim.cmd.new()
          error("x")
        end })]],
      }),
      "closed",
      "dropped by the timer"
    )
    eq(warned(), WARNING, "... with one warning, too")

    eq(pick(NOTE, "<CR>"), "closed line 5 n", "an action that runs")
    eq(warned(), "", "... warns about nothing")
    eq(pick(NOTE, "<Esc>"), "closed", "a menu that is closed")
    eq(warned(), "", "... warns about nothing")
    eq(
      pick(NOTE, "<CR>", { flash = true, on_pick = "vim.cmd('wincmd p')" }),
      "closed",
      "a menu that is left while the row is lit"
    )
    eq(warned(), "", "... warns about nothing")
  end)
  dofile(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/support/stop_child.lua")(chan)
  assert(done, err)

  -- ── without a main loop: the timer ───────────────────────────────────────
  local menu, runs = require("lib.nvim.ui.kit.menu"), 0
  local surf = menu.open({
    items = {
      {
        name = "Go",
        cmd = function()
          runs = runs + 1
        end,
      },
    },
    flash_on_select = false,
  })
  vim.api.nvim_buf_call(surf.bufnr, function()
    require("lib.nvim.ui.kit.chooser").submit()
  end)
  eq(menu.is_open(), false, "the menu closed")
  eq(runs, 0, "never in the call of the pick")
  vim.wait(2000, function()
    return runs > 0
  end, 5)
  vim.wait(30)
  eq(runs, 1, "the timer runs the action, once")
end
