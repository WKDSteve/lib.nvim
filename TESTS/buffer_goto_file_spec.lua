-- TESTS/buffer_goto_file_spec.lua — lib.nvim.buffer.goto_file: `gf` in a window pinned to its buffer opens the file
-- in another window, and finds it with gopath.nvim (a stand-in here) or as the built-in `gf` does.

return function(H)
  local ok = H.ok
  -- Tables by what is in them.
  local function eq(a, b, msg)
    ok(
      vim.deep_equal(a, b),
      ("%s: expected %s, got %s"):format(msg, vim.inspect(b), vim.inspect(a))
    )
  end
  local api, uv = vim.api, vim.uv
  local goto_file = require("lib.nvim.buffer.goto_file")
  local kit = require("lib.nvim.ui.kit")

  local function norm(path)
    return (path:gsub("\\", "/"))
  end
  local root = vim.fn.tempname() .. "-goto-file"
  vim.fn.mkdir(root .. "/sub", "p")
  root = norm(uv.fs_realpath(root))
  local function write(name, lines)
    vim.fn.writefile(lines, root .. "/" .. name)
  end
  write("a.lua", { "one", "two", "three four", "five" })
  write("other.txt", { "other" })
  write("sub/deep.lua", { "deep" })

  local before = {
    cwd = vim.fn.getcwd(),
    path = vim.o.path,
    sua = vim.o.suffixesadd,
    hidden = vim.o.hidden,
    gopath = package.loaded["gopath"],
    commands = package.loaded["gopath.commands"],
    preload = package.preload["gopath"],
    notify = vim.notify,
  }
  vim.cmd.cd(vim.fn.fnameescape(root))
  vim.o.hidden = true

  -- Without gopath.nvim, whatever is installed here.
  local function no_gopath()
    package.loaded["gopath"] = nil
    package.loaded["gopath.commands"] = nil
    package.preload["gopath"] = function()
      error("no gopath here")
    end
  end
  no_gopath()

  local function clean()
    for _, w in ipairs(api.nvim_list_wins()) do
      if api.nvim_win_is_valid(w) and api.nvim_win_get_config(w).relative ~= "" then
        pcall(api.nvim_win_close, w, true)
      end
    end
    vim.cmd("silent! tabonly | silent! only")
    vim.wo.winfixbuf = false
    vim.cmd("enew!")
  end
  local function shown(win)
    return norm(api.nvim_buf_get_name(api.nvim_win_get_buf(win or 0)))
  end
  ---A float pinned to its buffer, the cursor on `at` (default: the start) of its line.
  local function pinned_float(text, at)
    local buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_lines(buf, 0, -1, false, { text })
    local win = api.nvim_open_win(
      buf,
      true,
      { relative = "editor", row = 1, col = 1, width = 60, height = 3 }
    )
    vim.wo[win].winfixbuf = true
    api.nvim_win_set_cursor(win, { 1, at and assert(text:find(at, 1, true)) - 1 or 0 })
    return win, buf
  end
  local function press(keys)
    api.nvim_feedkeys(vim.keycode(keys), "mx", false)
  end

  -- The premise: the built-in key cannot do it.
  do
    clean()
    local win = pinned_float("see a.lua", "a.lua")
    local fine, err = pcall(vim.cmd, "normal! gf")
    ok(
      not fine and tostring(err):find("E1513", 1, true) ~= nil,
      "the built-in gf: " .. tostring(err)
    )
    eq(api.nvim_get_current_win(), win, "and stays")
  end

  -- 1) The window the float came from, not the first one of the list.
  do
    clean()
    vim.cmd("edit other.txt")
    vim.cmd("vsplit")
    local wins = api.nvim_tabpage_list_wins(0)
    api.nvim_set_current_win(wins[1])
    api.nvim_set_current_win(wins[2])
    local win, buf = pinned_float("see a.lua:3:7: boom", "a.lua")
    goto_file.map(buf)
    press("gf")
    eq(api.nvim_get_current_win(), wins[2], "the window it came from")
    eq(shown(), root .. "/a.lua", "shows the file")
    eq(api.nvim_win_get_cursor(0), { 3, 6 }, "at the line and column that follow")
    eq(shown(wins[1]), root .. "/other.txt", "the other window keeps its file")
    eq(api.nvim_win_get_buf(win), buf, "the float keeps its buffer")
    ok(vim.wo[win].winfixbuf, "and its pin")
  end

  -- 2) The last window is pinned, a sidebar or a panel: another one is taken.
  for name, spoil in pairs({
    pinned = function(win)
      vim.wo[win].winfixbuf = true
    end,
    sidebar = function(win)
      api.nvim_win_set_buf(win, api.nvim_create_buf(false, true))
      vim.bo[api.nvim_win_get_buf(win)].filetype = "neo-tree"
    end,
    panel = function(win)
      api.nvim_win_set_buf(win, api.nvim_create_buf(false, true))
    end,
  }) do
    clean()
    vim.cmd("edit other.txt")
    vim.cmd("vsplit")
    local bad = api.nvim_get_current_win()
    spoil(bad)
    local kept = api.nvim_win_get_buf(bad)
    pinned_float("a.lua")
    eq({ goto_file.at_cursor() }, { true }, name .. ": opened")
    ok(api.nvim_get_current_win() ~= bad, name .. ": elsewhere")
    eq(api.nvim_win_get_buf(bad), kept, name .. ": keeps its buffer")
    eq(shown(), root .. "/a.lua", name .. ": shows the file")
    eq(#api.nvim_tabpage_list_wins(0), 3, name .. ": no window was made")
  end

  -- 3) No window takes it: a new split, free of the pin, made from the ordinary window.
  do
    clean()
    vim.cmd("edit other.txt")
    local only = api.nvim_get_current_win()
    vim.wo[only].winfixbuf = true
    pinned_float("a.lua")
    eq({ goto_file.at_cursor() }, { true }, "opened in a split")
    local new = api.nvim_get_current_win()
    eq(shown(), root .. "/a.lua", "the split shows the file")
    eq(api.nvim_win_get_config(new).relative, "", "it is no float")
    ok(not vim.wo[new].winfixbuf, "it is not pinned")
    eq(shown(only), root .. "/other.txt", "the pinned window keeps its file")
    vim.wo[only].winfixbuf = false
  end

  -- 3b) No room for a split (E36): a tab page.
  do
    clean()
    vim.cmd("edit other.txt")
    vim.wo.winfixbuf = true
    local high = vim.o.winminheight
    vim.o.winheight = 200
    vim.o.winminheight = math.max(1, vim.o.lines - vim.o.cmdheight - 4)
    pinned_float("a.lua")
    local got = { goto_file.at_cursor() }
    vim.o.winminheight = high
    vim.o.winheight = 1
    eq(got, { true }, "opened without room for a split")
    eq(shown(), root .. "/a.lua", "the tab page shows the file")
    eq(#api.nvim_list_tabpages(), 2, "a tab page was made")
  end

  -- 4) A buffer that may not be left keeps its window.
  do
    clean()
    vim.o.hidden = false
    vim.cmd("edit other.txt")
    local win = api.nvim_get_current_win()
    api.nvim_buf_set_lines(0, 0, -1, false, { "unsaved" })
    pinned_float("a.lua")
    eq({ goto_file.at_cursor() }, { true }, "opened beside unsaved changes")
    eq(shown(win), root .. "/other.txt", "the unsaved file stays")
    eq(shown(), root .. "/a.lua", "the split shows the file")
    vim.o.hidden = true
    vim.cmd("bwipeout! other.txt")
  end

  -- 5) How the built-in look-up reads a line.
  do
    vim.o.path = root .. "/sub"
    vim.o.suffixesadd = ".lua"
    for _, c in ipairs({
      { "deep", nil, "sub/deep.lua" }, -- 'path' and 'suffixesadd'
      { "at a.lua(4): x", "a.lua", "a.lua", 4 },
      { "a.lua:2", nil, "a.lua", 2 },
      { 'File "a.lua", line 3, in x', "a.lua", "a.lua", 3 },
      { root .. "/a.lua:4: E5108", nil, "a.lua", 4 },
      { "a.lua:2 and a.lua:3", "a.lua:3", "a.lua", 3 }, -- the one under the cursor
      { "a.lua.", nil, "a.lua" },
    }) do
      clean()
      pinned_float(c[1], c[2])
      local target, err = goto_file.resolve()
      ok(target ~= nil, c[1] .. ": " .. tostring(err))
      eq(target and norm(target.path), root .. "/" .. c[3], c[1])
      eq(target and target.lnum, c[4], c[1] .. ": the line")
    end
    vim.o.path, vim.o.suffixesadd = before.path, before.sua
  end

  -- 5b) A file that cannot be opened: the split made for it goes, the focus comes back.
  do
    clean()
    vim.wo.winfixbuf = true
    write("fresh.lua", { "fresh" }) -- not loaded yet: it is read
    local win = pinned_float("fresh.lua")
    local group = api.nvim_create_augroup("lib_goto_file_spec", {})
    api.nvim_create_autocmd("BufReadPre", {
      group = group,
      callback = function()
        error("refused")
      end,
    })
    local fine, err = goto_file.at_cursor()
    api.nvim_del_augroup_by_id(group)
    eq(fine, false, "a failing open is reported")
    ok(err and err:find("refused", 1, true) ~= nil, "with its reason: " .. tostring(err))
    eq(api.nvim_get_current_win(), win, "the focus is back")
    eq(#api.nvim_tabpage_list_wins(0), 2, "no empty split stays")
  end

  -- 6) Nothing there: nothing happens, and it is said.
  do
    clean()
    local win, buf = pinned_float("nothing-here.lua")
    local fine, err = goto_file.at_cursor()
    eq(fine, false, "a missing file is not opened")
    ok(err and err:find("nothing-here.lua", 1, true) ~= nil, "and named: " .. tostring(err))
    eq(api.nvim_get_current_win(), win, "the focus stays")
    api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
    eq(
      { goto_file.at_cursor() },
      { false, "no file name under the cursor" },
      "an empty line is no error"
    )
    local said
    vim.notify = function(msg, level)
      said = { msg, level }
    end
    goto_file.map(buf)
    press("gf")
    vim.notify = before.notify
    eq(said, { "no file name under the cursor", vim.log.levels.WARN }, "the key warns")
  end

  -- 7) gopath.nvim is asked first and opens what it found, in the window that takes it.
  do
    clean()
    vim.cmd("edit other.txt")
    local win = api.nvim_get_current_win()
    local answer, asked, opened
    package.preload["gopath"] = nil
    package.loaded["gopath"] = {
      resolve = function(opts)
        asked = opts
        return answer
      end,
    }
    package.loaded["gopath.commands"] = {
      open_result = function(res, kind)
        opened = { res = res, kind = kind, win = api.nvim_get_current_win() }
      end,
    }
    answer =
      { kind = "file", path = root .. "/a.lua", exists = true, range = { line = 2, col = 3 } }
    local float = pinned_float("…/a.lua")
    eq({ goto_file.at_cursor() }, { true }, "gopath's answer is opened")
    eq(asked, { shares = true }, "asked as for a key of the user")
    eq(opened, { res = answer, kind = "edit", win = win }, "by gopath, in the other window")

    opened = nil
    api.nvim_set_current_win(float)
    answer = { kind = "url", path = "https://example.com" }
    eq({ goto_file.at_cursor() }, { true }, "a URL is handed over")
    eq(opened and opened.win, float, "without leaving the view")

    opened = nil
    answer = { kind = "file", path = root .. "/gone.lua", exists = false }
    eq(goto_file.at_cursor(), false, "a guess that does not exist is not opened")
    eq(opened, nil, "nor handed over")

    -- an older gopath without `open_result`
    package.loaded["gopath.commands"] = {}
    answer =
      { kind = "file", path = root .. "/a.lua", exists = true, range = { line = 2, col = 3 } }
    eq({ goto_file.at_cursor() }, { true }, "opened without gopath's opener")
    eq(shown(win), root .. "/a.lua", "in the other window")
    eq(api.nvim_win_get_cursor(win), { 2, 2 }, "at gopath's place")
    no_gopath()
  end

  -- 8) The views of the kit have the key.
  do
    clean()
    vim.cmd("edit other.txt")
    local win = api.nvim_get_current_win()
    local log = assert(kit.message_log({
      entries = { { time_ms = 0, content = "a.lua:2: boom" } },
      now_ms = function()
        return 0
      end,
    }))
    api.nvim_win_set_cursor(0, { 1, api.nvim_get_current_line():find("a.lua", 1, true) - 1 })
    press("gf")
    eq(api.nvim_get_current_win(), win, "message_log: the window it came from")
    eq(shown(), root .. "/a.lua", "message_log: shows the file")
    eq(api.nvim_win_get_cursor(0)[1], 2, "message_log: at the line")
    log:close()

    clean()
    vim.cmd("edit other.txt")
    local view = assert(kit.viewer({ lines = { "a.lua" } }))
    press("gf")
    eq(shown(), root .. "/a.lua", "viewer: shows the file")
    view:close()

    local own = assert(kit.viewer({ lines = { "a.lua" }, goto_file = false }))
    eq(vim.fn.maparg("gf", "n", false, true).buffer, nil, "goto_file = false leaves the key alone")
    own:close()

    local ran = false
    local keyed = assert(kit.viewer({
      lines = { "a.lua" },
      keys = {
        {
          lhs = "gf",
          desc = "mine",
          run = function()
            ran = true
          end,
        },
      },
    }))
    press("gf")
    ok(ran, "a key gf of the caller wins")
    keyed:close()
  end

  clean()
  package.loaded["gopath"] = before.gopath
  package.loaded["gopath.commands"] = before.commands
  package.preload["gopath"] = before.preload
  vim.o.hidden = before.hidden
  vim.cmd.cd(vim.fn.fnameescape(before.cwd))
  vim.fn.delete(root, "rf")
end
