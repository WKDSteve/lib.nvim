---@diagnostic disable: need-check-nil
-- TESTS/contextmenu_click_spec.lua -- lib.nvim.contextmenu.bind_buffer: a right click acts on the line under the pointer.
--
-- A headless run has no pointer, so an embedded Neovim with an attached screen gets real clicks (`nvim_input_mouse`).
-- The provider notes what it was asked with and where the cursor was; it answers no items, so no menu is drawn.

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

  local clicks = 0
  ---Click at a screen cell (1-based) and say what the provider got: "3@3" is click.line @ cursor line, "none" a click
  ---that hit no line, "nil" no argument, "" that it was not asked.
  ---@param row integer
  ---@param col? integer
  ---@return string
  local function click(row, col)
    clicks = clicks + 1
    lua("_G.ASKED, _G.SEEN = '', false")
    vim.rpcrequest(chan, "nvim_input_mouse", "right", "press", "", 0, row - 1, (col or 3) - 1)
    vim.rpcrequest(chan, "nvim_input_mouse", "right", "release", "", 0, row - 1, (col or 3) - 1)
    vim.wait(3000, function()
      return lua("return _G.SEEN")
    end, 5)
    eq(lua("return _G.SEEN"), true, "click " .. clicks .. " was read")
    return lua("return _G.ASKED")
  end

  ---A fresh window with `lines`, the cursor on line 1 and the menu bound.
  ---@param lines string[]
  ---@param more? string  Lua run after it
  local function scene(lines, more)
    lua(
      [[
        vim.cmd("silent! only! | enew!")
        vim.api.nvim_buf_set_lines(0, 0, -1, false, ...)
        vim.api.nvim_win_set_cursor(0, { 1, 0 })
        _G.bind(0)
      ]],
      lines
    )
    if more then
      lua(more)
    end
    vim.rpcrequest(chan, "nvim_command", "redraw")
  end

  local done, err = pcall(function()
    vim.rpcrequest(chan, "nvim_ui_attach", 60, 20, {})
    lua("vim.opt.rtp:append(...)", root)
    lua([[
      vim.o.mouse, vim.o.mousemodel, vim.o.mousetime = "a", "extend", 0
      function _G.bind(buf, opts)
        require("lib.nvim.contextmenu").bind_buffer(buf, function(...)
          local c = ...
          local what = select("#", ...) > 0 and c and (c.line or "none") or "nil"
          _G.ASKED = what .. "@" .. vim.api.nvim_win_get_cursor(0)[1]
          return {}
        end, opts)
      end
      -- told after the mapping ran, whether or not the provider was asked
      vim.on_key(function(key)
        if vim.fn.keytrans(key):find("RightRelease") then
          vim.schedule(function() _G.SEEN = true end)
        end
      end)
    ]])

    local abc = { "aaa", "bbb", "ccc" }

    scene(abc)
    eq(click(2), "2@2", "the clicked line, not the one the cursor was on")
    eq(click(3, 40), "3@3", "right of the text of a line")
    eq(click(4), "none@3", "right below the last line: no line, the cursor stays")
    eq(click(1), "1@1", "back up")
    eq(click(12), "none@1", "far below the last line")
    eq(click(19), "", "the status line of the window: no menu")
    eq(click(20), "", "the command line: no menu")

    scene(abc, [[vim.wo.winbar = "bar"]])
    eq(click(1), "", "the winbar: no menu")
    eq(click(4), "3@3", "the winbar takes a row")
    eq(click(5), "none@3", "below the last line under a winbar")

    scene(abc, [[vim.cmd("vsplit | enew | wincmd p")]])
    eq(click(2, 5), "", "a click in the other window: no menu")
    eq(lua("return vim.api.nvim_win_get_cursor(0)[1]"), 1, "... and the cursor stays")
    eq(click(2, 45), "2@2", "a click in its own window")

    scene({ "aaa", ("x"):rep(150), "ccc" })
    eq(click(4), "2@2", "a later row of a wrapped line")
    eq(click(5), "3@3", "the line below a wrapped one")
    eq(click(6), "none@3", "below, after a wrapped line")

    scene(
      { "aaa", ("x"):rep(150) },
      [[
      vim.wo.wrap = false
      vim.fn.winrestview({ lnum = 2, col = 140, topline = 1, leftcol = 90 })
    ]]
    )
    eq(click(3), "none@2", "scrolled sideways: below the last line")
    eq(click(2), "2@2", "scrolled sideways: the line")
    lua("vim.wo.wrap = true")

    scene(
      { "aaa", "bbb", "ccc", "ddd", "eee" },
      [[
      vim.wo.foldmethod = "manual"
      vim.cmd("2,3fold | 4,5fold")
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
    ]]
    )
    eq(click(3), "4@4", "a closed fold at the end is a line")
    eq(click(4), "none@4", "below a closed fold")
    eq(click(2), "2@2", "a closed fold in the middle")

    scene(
      abc,
      [[
      local ns = vim.api.nvim_create_namespace("t")
      for l = 0, 2 do
        vim.api.nvim_buf_set_extmark(0, ns, l, 0, { virt_lines = { { { "virtual" } } } })
      end
    ]]
    )
    eq(click(2), "none@1", "a virtual line is no line")
    eq(click(3), "2@2", "the line after it")
    eq(click(5), "3@3", "the last line")
    eq(click(6), "none@3", "the virtual line below the last one")

    local many = {}
    for i = 1, 100 do
      many[i] = "line " .. i
    end
    scene(many, [[vim.fn.winrestview({ lnum = 60, topline = 50 })]])
    eq(click(3), "52@52", "a scrolled window")
    lua("vim.fn.winrestview({ lnum = 98, topline = 96 })")
    eq(click(5), "100@100", "scrolled past the end: the last line")
    eq(click(6), "none@100", "scrolled past the end: below it")

    scene(
      abc,
      [[
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "aaa", "bbb" })
      vim.api.nvim_open_win(buf, true, {
        relative = "editor", row = 4, col = 4, width = 20, height = 5, border = "rounded",
      })
      _G.bind(buf)
    ]]
    )
    eq(click(5, 8), "", "the border of a float: no menu")
    eq(click(7, 8), "2@2", "the border takes a row")
    eq(click(8, 8), "none@2", "below the last line of a float")
    eq(click(2, 40), "", "beside the float: no menu")

    -- an open selection is the provider's: nothing is moved, and it is told nothing
    scene(abc)
    vim.rpcrequest(chan, "nvim_input", "Vj")
    eq(click(3), "nil@2", "Visual mode: the cursor stays on the selection")
    vim.rpcrequest(chan, "nvim_input", "<Esc>")

    -- a key of the keyboard: the cursor's line is meant, wherever the pointer rests
    scene(abc, [[_G.bind(0, { keymap = "<F9>" }) _G.ASKED = ""]])
    vim.rpcrequest(chan, "nvim_input", "<F9>")
    eq(lua("return _G.ASKED"), "nil@1", "a keyboard trigger")
  end)
  dofile(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/support/stop_child.lua")(chan)
  if not done then
    error(err, 0)
  end
end
