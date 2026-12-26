-- TESTS/ui_kit_prompt_keeps_cursor_spec.lua -- a kit prompt gives the window below back with its cursor where it was.
--
-- The Insert mode of a prompt that closes ends in the window below, and the end of Insert mode steps the cursor to
-- the left there. Every window that is typed into goes through `input.finish_typing`.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  -- `ask(component, callback)` opens one of them; `callback` runs when it is answered or left.
  local setup = [[
    file = vim.api.nvim_get_current_win()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "0123456789", "aäöü€b", "", "\tx\ty", "last" })
    function ask(component, callback)
      local cb = function() got[#got + 1] = "closed"; if callback then callback() end end
      handle = kit[component]({
        items = { "abc", "abd" },
        fields = { { name = "a", label = "A" } }, -- of a sheet
        render = function(item, surf) surf:set_lines({ item }) end,
        on_submit = component ~= "compare" and cb or nil,
        on_cancel = component ~= "compare" and cb or nil,
        -- a picker that is left calls only this one, and before its window is gone
        on_close = component == "compare" and cb or component == "picker" and function()
          got[#got + 1] = "closed"
        end or nil,
      })
    end
    function at()
      local c = vim.api.nvim_win_get_cursor(0)
      return ("%d,%d+%d %s"):format(c[1], c[2], vim.fn.winsaveview().coladd, vim.api.nvim_get_mode().mode)
    end
  ]]

  local components = { "input", "live_input", "picker", "compare", "sheet" }
  -- what closes each one; `<CR>` of a compare marks an item instead
  local keys_of = {
    input = { "a<CR>", "<CR>", "<Esc>" },
    live_input = { "a<CR>", "<CR>", "<Esc>" },
    picker = { "a<CR>", "<CR>", "<Esc>" },
    compare = { "a<Esc>", "<Esc>" },
    sheet = { "a<CR>", "<CR>", "a<Esc>", "<Esc>" },
  }

  for _, component in ipairs(components) do
    typed.with(function(child)
      child.lua(setup)
      local function answered(keys, callback)
        child.lua("got = {}; ask(...)", component)
        eq(child.mode().mode, "i", component .. ": the prompt is typed into")
        if callback then
          child.lua(callback)
        end
        child.type(keys)
        eq(child.wait("got[1]"), "closed", component .. " " .. keys .. ": answered")
        return child.lua("return at()")
      end

      -- 1. the cursor stays, wherever it stands
      local places = {
        { 1, 5, "in a line" },
        { 1, 9, "at its end" },
        { 1, 0, "in column 0" },
        { 2, 1, "on a character of two bytes" },
        { 2, 7, "on one of three bytes" },
        { 2, 10, "after them, at the end" },
        { 3, 0, "in an empty line" },
        { 4, 2, "on a tab" },
      }
      for _, keys in ipairs(keys_of[component]) do
        for _, p in ipairs(places) do
          child.lua("vim.api.nvim_win_set_cursor(0, { ... })", p[1], p[2])
          eq(
            answered(keys),
            ("%d,%d+0 n"):format(p[1], p[2]),
            component .. " " .. keys .. " " .. p[3]
          )
        end
      end

      -- 'virtualedit': behind the end of the line, and inside of a tab
      child.lua("vim.o.virtualedit = 'all'")
      for _, p in ipairs({
        { 1, 10, 4 },
        { 4, 0, 3 },
        { 4, 0, 7 },
        { 1, 5, 0 },
        { 1, 9, 0 },
        { 2, 7, 0 },
        { 3, 0, 0 },
        { 3, 0, 2 },
      }) do
        child.lua(
          "local l, c, a = ...; vim.fn.winrestview({ lnum = l, col = c, coladd = a })",
          p[1],
          p[2],
          p[3]
        )
        local before = child.lua("return at()")
        eq(answered("<Esc>"), before, component .. ": virtualedit " .. before)
      end
      child.lua("vim.o.virtualedit = ''")

      -- a long line without 'wrap': the window does not scroll either
      child.lua([[vim.wo.wrap = false
        vim.api.nvim_buf_set_lines(0, 4, 5, false, { ("0123456789"):rep(30) })
        vim.api.nvim_win_set_cursor(0, { 5, vim.o.columns - 1 })
        vim.cmd("redraw")]])
      local view = child.lua("return vim.fn.winsaveview()")
      answered("<Esc>")
      child.lua("vim.cmd('redraw')")
      local now = child.lua("return vim.fn.winsaveview()")
      eq(
        now.col .. "/" .. now.leftcol,
        view.col .. "/" .. view.leftcol,
        component .. ": the view at the right edge"
      )
      child.lua("vim.wo.wrap = true")
    end)

    -- closed from Lua while it is typed into
    typed.with(function(child)
      child.lua(setup .. " vim.api.nvim_win_set_cursor(0, { 1, 5 }); ask(...)", component)
      child.lua("vim.api.nvim_win_close(0, true)")
      eq(child.lua("return at()"), "1,5+0 n", component .. ": its window was closed")
    end)

    -- 2. what the callback does holds
    for _, case in ipairs({
      { "vim.api.nvim_win_set_cursor(0, { 2, 3 })", "2,3+0 n", "it moved the cursor" },
      { "vim.api.nvim_set_current_line('0123')", "1,3+0 n", "it shortened the line" },
      {
        "vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'new' })",
        "2,5+0 n",
        "it added a line above",
      },
      {
        "vim.cmd('enew!'); vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'other' }); vim.api.nvim_win_set_cursor(0, { 1, 2 })",
        "1,2+0 n",
        "it changed the buffer",
      },
      {
        "vim.cmd('split'); vim.api.nvim_win_set_cursor(0, { 2, 1 })",
        "2,1+0 n",
        "it changed the window",
      },
    }) do
      typed.with(function(child)
        child.lua(setup .. " vim.api.nvim_win_set_cursor(0, { 1, 5 })")
        child.lua("ask(..., function() " .. case[1] .. " end)", component)
        child.type(component == "picker" and "<CR>" or "<Esc>")
        eq(child.lua("return at()"), case[2], component .. ": " .. case[3])
        if case[3] == "it changed the window" then
          eq(
            child.lua("return vim.api.nvim_win_get_cursor(file)[2]"),
            5,
            component .. ": the one below"
          )
        end
      end)
    end

    -- a chain: the prompt that a callback opens knows where the first one came from
    typed.with(function(child)
      child.lua(setup .. " vim.api.nvim_win_set_cursor(0, { 1, 5 })")
      child.lua("local c = ...; ask(c, function() ask(c) end)", component)
      child.type(component == "picker" and "<CR>" or "<Esc>")
      eq(child.mode().mode, "i", component .. ": the next prompt is typed into")
      child.type("a<Esc>")
      eq(child.lua("return at()"), "1,5+0 n", component .. ": after a chain of two")
    end)

    -- 3. from Insert mode: ended as <Esc> ends it; closed without the focus: nothing moves, the mode stays
    typed.with(function(child)
      child.lua(setup .. " vim.api.nvim_win_set_cursor(0, { 1, 5 })")
      child.lua("local c = ...; vim.keymap.set('i', '<F5>', function() ask(c) end)", component)
      child.type("i<F5>")
      child.type("<Esc>")
      eq(child.lua("return at()"), "1,4+0 n", component .. ": opened from Insert mode")

      child.lua(
        "vim.api.nvim_win_set_cursor(0, { 1, 5 }); ask(...); vim.api.nvim_set_current_win(file)",
        component
      )
      child.type("<Esc>")
      child.lua("vim.api.nvim_win_set_cursor(file, { 1, 5 })")
      child.type("i")
      child.lua("handle.close(handle)")
      eq(
        child.lua("return at()"),
        "1,5+0 i",
        component .. ": closed while the user types elsewhere"
      )
    end)

    -- 4. no jump on the screen, no autocommand left behind
    typed.with(function(child)
      child.lua(setup .. [[
        vim.o.lines, vim.o.columns = 30, 100
        vim.api.nvim_win_set_cursor(0, { 1, 5 })
        hooks = function() return #vim.api.nvim_get_autocmds({ event = { "InsertLeave", "InsertLeavePre", "ModeChanged" } }) end
        before = hooks()
        kept = function() return pcall(vim.api.nvim_get_autocmds, { group = "lib_kit_input_keep_cursor" })
          and #vim.api.nvim_get_autocmds({ group = "lib_kit_input_keep_cursor" }) or 0 end
        ask(...)
        drawn, moved = {}, 0
        vim.api.nvim_set_decoration_provider(vim.api.nvim_create_namespace("drawn"), {
          on_win = function(_, win) if win == file then drawn[#drawn + 1] = vim.api.nvim_win_get_cursor(win)[2] end end,
        })
        vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, { callback = function()
          if vim.api.nvim_get_current_win() == file and vim.api.nvim_win_get_cursor(file)[2] ~= 5 then moved = moved + 1 end
        end })]], component)
      child.type("a<Esc>")
      child.lua("vim.cmd('redraw!')")
      local drawn = child.lua("return drawn")
      eq(#drawn > 0, true, component .. ": the window below was drawn")
      for _, col in ipairs(drawn) do
        eq(col, 5, component .. ": each time with the cursor in its place")
      end
      eq(child.lua("return moved"), 0, component .. ": no CursorMoved from another place")
      eq(child.lua("return hooks() - before"), 0, component .. ": no autocommand is left")

      -- nor when the end of Insert mode tells nobody
      child.lua("ask(...); vim.o.eventignore = 'InsertLeave,InsertLeavePre'", component)
      child.type("a<Esc>")
      child.lua("vim.o.eventignore = ''")
      eq(child.wait("kept() == 0"), true, component .. ": no hook waits for the next Insert mode")
    end)

    -- 5. the code that closes it sees the cursor where it is, and what it does after that holds
    for _, case in ipairs({
      { "seen = at()", "1,5+0", "reads the cursor", also = "seen == '1,5+0 i'" },
      { "vim.api.nvim_win_set_cursor(0, { 2, 3 })", "2,3+0", "moves it" },
      { "vim.api.nvim_win_set_cursor(0, { 1, 6 })", "1,6+0", "moves it one to the right" },
      { "vim.api.nvim_win_set_cursor(0, { 1, 4 })", "1,4+0", "moves it one to the left" },
      {
        "vim.api.nvim_put({ '|' }, 'c', false, true)",
        "1,6+0",
        "puts text",
        also = "line() == '01234|56789'",
      },
      { "vim.api.nvim_buf_set_text(0, 0, 0, 0, 0, { 'ab' })", "1,7+0", "puts text before it" },
      { "vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'new' })", "2,5+0", "adds a line above" },
      { "vim.cmd('split'); vim.api.nvim_win_set_cursor(0, { 2, 3 })", "2,3+0", "opens a window" },
      {
        "vim.cmd('enew!'); vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'other' }); vim.api.nvim_win_set_cursor(0, { 1, 2 })",
        "1,2+0",
        "changes the buffer",
      },
      {
        "local w = vim.api.nvim_get_current_win(); vim.cmd('split'); vim.api.nvim_win_set_cursor(0, { 2, 3 }); vim.api.nvim_win_close(w, true)",
        "2,3+0",
        "closes the window below",
      },
    }) do
      typed.with(function(child)
        child.lua(
          setup
            .. [[
          local c, code = ...
          line = function() return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] end
          vim.api.nvim_win_set_cursor(0, { 1, 5 })
          ask(c)
          vim.keymap.set("i", "<F6>", function() handle.close(handle); load(code)() end, { buffer = true })]],
          component,
          case[1]
        )
        child.type("a<F6>")
        eq(
          child.lua("return at()"),
          case[2] .. " n",
          component .. ", the key that closes it " .. case[3]
        )
        if case.also then
          eq(
            child.lua("return " .. case.also),
            true,
            component .. ", " .. case[3] .. ": " .. case.also
          )
        end
        -- the next Insert mode is the user's: it ends as always
        child.type("0lli")
        child.type("<Esc>")
        eq(
          child.lua("return vim.api.nvim_win_get_cursor(0)[2]"),
          1,
          component .. ", " .. case[3] .. ": then i<Esc>"
        )
      end)
    end

    -- the key that closes it goes on typing: no hook waits for the end of that
    for what, code in pairs({
      ["asks the next question"] = "ask(c)",
      ["starts Insert mode"] = "vim.cmd('startinsert')",
      ["starts Insert mode later"] = "vim.schedule(function() vim.cmd('startinsert') end)",
      ["feeds an i"] = "vim.api.nvim_feedkeys('i', 'n', false)",
    }) do
      typed.with(function(child)
        child.lua(setup .. [[
          c = ...
          kept = function() return #vim.api.nvim_get_autocmds({ group = "lib_kit_input_keep_cursor" }) end
          vim.api.nvim_win_set_cursor(0, { 1, 5 })
          ask(c)
          vim.keymap.set("i", "<F6>", function() handle.close(handle); load(code)() end, { buffer = true })
          code = select(2, ...)]], component, code)
        child.type("a<F6>")
        eq(
          child.wait("kept() == 0"),
          true,
          component .. ", the key " .. what .. ": no hook is left"
        )
        child.type("<Esc><Esc>")
        child.lua(
          "while vim.api.nvim_win_get_config(0).relative ~= '' do vim.api.nvim_win_close(0, true) end"
        )
        child.type("<Esc>")
        child.lua("vim.api.nvim_win_set_cursor(0, { 1, 5 })")
        child.type("i")
        child.type("<Esc>")
        eq(
          child.lua("return at()"),
          "1,4+0 n",
          component .. ", " .. what .. ": the user's own <Esc> steps"
        )
      end)
    end

    -- others that put the cursor back themselves (pickers.nvim does), set up before or after
    for _, order in ipairs({ "before", "after" }) do
      typed.with(function(child)
        child.lua(setup .. [[
          local c, order = ...
          vim.api.nvim_win_set_cursor(0, { 1, 5 })
          local function theirs()
            local mark
            vim.api.nvim_create_autocmd("InsertLeavePre", { once = true, callback = function() mark = vim.api.nvim_win_get_cursor(0) end })
            vim.api.nvim_create_autocmd("InsertLeave", { once = true, callback = function() vim.api.nvim_win_set_cursor(0, mark) end })
          end
          ask(c)
          vim.keymap.set("i", "<F6>", function()
            if order == "before" then theirs() end
            handle.close(handle)
            if order == "after" then theirs() end
          end, { buffer = true })]], component, order)
        child.type("a<F6>")
        eq(
          child.lua("return at()"),
          "1,5+0 n",
          component .. ": another one that keeps the cursor, set up " .. order
        )
      end)
    end

    -- another InsertLeavePre goes elsewhere: the step is taken there, and nothing is put back anywhere
    for what, code in pairs({
      window = "vim.api.nvim_set_current_win(other)",
      buffer = "vim.api.nvim_win_set_buf(0, vim.api.nvim_win_get_buf(other)); vim.api.nvim_win_set_cursor(0, { 1, 3 })",
    }) do
      typed.with(function(child)
        child.lua(setup .. [[
          local c, code = ...
          vim.cmd("vnew")
          vim.api.nvim_buf_set_lines(0, 0, -1, false, { "another line" })
          vim.api.nvim_win_set_cursor(0, { 1, 3 })
          other = vim.api.nvim_get_current_win()
          vim.bo.bufhidden = "hide"
          vim.api.nvim_set_current_win(file)
          vim.bo.bufhidden = "hide"
          vim.api.nvim_win_set_cursor(0, { 1, 5 })
          ask(c)
          vim.keymap.set("i", "<F6>", function()
            handle.close(handle)
            vim.api.nvim_create_autocmd("InsertLeavePre", { once = true, callback = function() load(code)() end })
          end, { buffer = true })]], component, code)
        child.type("a<F6>")
        eq(
          child.lua("return vim.api.nvim_get_current_line()"),
          "another line",
          component .. ": in the other " .. what
        )
        eq(
          child.lua("return at()"),
          "1,2+0 n",
          component .. ": the other " .. what .. " is left alone"
        )
        if what == "window" then
          eq(
            child.lua("return vim.api.nvim_win_get_cursor(file)[2]"),
            5,
            component .. ": and so is the one before"
          )
        end
      end)
    end

    -- the same buffer in both windows: it is the window that counts
    typed.with(function(child)
      child.lua(setup .. [[
        local c = ...
        vim.cmd("vsplit")
        vim.api.nvim_win_set_cursor(0, { 2, 3 })
        other = vim.api.nvim_get_current_win()
        vim.api.nvim_set_current_win(file)
        vim.api.nvim_win_set_cursor(0, { 1, 5 })
        ask(c)
        vim.keymap.set("i", "<F6>", function()
          handle.close(handle)
          vim.api.nvim_create_autocmd("InsertLeavePre", { once = true, callback = function() vim.api.nvim_set_current_win(other) end })
        end, { buffer = true })]], component)
      child.type("a<F6>")
      eq(
        child.lua("return vim.api.nvim_get_current_win() == other"),
        true,
        component .. ": in the other window"
      )
      eq(child.lua("return at()"), "2,1+0 n", component .. ": the step is left alone there")
      eq(
        child.lua("return vim.api.nvim_win_get_cursor(file)[2]"),
        5,
        component .. ": and nothing moves in the first"
      )
    end)

    -- two, one right after the other
    typed.with(function(child)
      child.lua(setup .. [[
        c = ...
        vim.api.nvim_win_set_cursor(0, { 1, 5 })
        vim.keymap.set("n", "<F5>", function() ask(c) end)]], component)
      child.type("<F5>a<Esc><F5>b<Esc>")
      eq(child.lua("return at()"), "1,5+0 n", component .. ": two in one go")
    end)
  end

  -- a sheet starts Insert mode again on every text row: where it was opened from is what counts
  typed.with(function(child)
    child.lua(setup .. [[
      function rows(first)
        kit.sheet({ fields = {
          { name = "a", label = "A" },
          { name = "b", label = "B", kind = "select", choices = { "x", "y" } },
          { name = "c", label = "C" },
        } }):focus_field(first)
      end
      vim.keymap.set("i", "<F5>", function() rows("a") end)]])
    for _, keys in ipairs({
      "<Esc>",
      "<Tab><Esc>",
      "<Tab><Tab><Esc>",
      "<Tab>x<S-Tab><Esc>",
    }) do
      child.lua("vim.api.nvim_win_set_cursor(0, { 1, 5 }); rows('a')")
      child.type(keys)
      eq(child.lua("return at()"), "1,5+0 n", "sheet, several rows: " .. keys)
      child.lua("vim.api.nvim_win_set_cursor(0, { 1, 5 }); rows('b')")
      child.type(keys)
      eq(child.lua("return at()"), "1,5+0 n", "sheet, from the select: " .. keys)
    end
    child.type("i<F5>")
    child.type("<Tab><Tab><Esc>")
    eq(child.lua("return at()"), "1,4+0 n", "sheet, opened from Insert mode, on its third row")
  end)

  -- a chain from a picker's `on_close`, which runs while its window still closes
  typed.with(function(child)
    child.lua(setup .. [[ vim.api.nvim_win_set_cursor(0, { 1, 5 })
      kit.picker({ items = { "abc" }, on_close = function() ask("input") end })]])
    child.type("<Esc>")
    child.type("a<Esc>")
    eq(child.lua("return got[1] .. at()"), "closed1,5+0 n", "a prompt opened by on_close")
  end)

  -- from a terminal: back in it, whatever mode; its cursor is its own
  typed.with(function(child)
    child.lua(setup .. [[
      vim.cmd("enew")
      vim.g.term_job = vim.fn.jobstart({ vim.v.progpath, "-u", "NONE", "-i", "NONE", "-n", "--headless" }, { term = true })
      vim.keymap.set("t", "<F5>", function() ask("input") end)
      vim.cmd("startinsert")]])
    child.type("<F5>")
    eq(
      child.wait("vim.api.nvim_get_mode().mode == 'i'"),
      true,
      "the prompt over a terminal is typed into"
    )
    child.type("a<CR>")
    eq(child.lua("return got[1] .. vim.bo.buftype"), "closedterminal", "back in the terminal")
    -- the terminal job first: the quitting child would end it per jobstop
    child.lua("require('lib.nvim.cross.stop_job')(vim.g.term_job, 5000)")
  end)
end
