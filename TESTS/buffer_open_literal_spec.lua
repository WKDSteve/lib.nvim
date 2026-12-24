-- TESTS/buffer_open_literal_spec.lua — lib.nvim.buffer.open_literal: the file that is opened is the
-- one named, whatever characters the name holds.

return function(H)
  local eq, ok = H.eq, H.ok
  local api, uv = vim.api, vim.uv
  local open = require("lib.nvim.buffer.open_literal")
  local windows = vim.fn.has("win32") == 1

  local function norm(path)
    return windows and (path:gsub("\\", "/")) or path
  end
  local function clean()
    vim.cmd("silent! tabonly | silent! only | enew!")
  end
  local function name_of(buf)
    return norm(api.nvim_buf_get_name(buf or 0))
  end

  local root = vim.fn.tempname() .. "-open-literal"
  vim.fn.mkdir(root, "p")
  root = norm(uv.fs_realpath(root))
  local before = vim.fn.getcwd()
  local hidden, var = vim.o.hidden, vim.env.LIB_OPEN_LITERAL
  vim.env.LIB_OPEN_LITERAL = "other"
  vim.o.hidden = true
  vim.g.lib_open_literal_ran = nil
  vim.cmd.cd(vim.fn.fnameescape(root))

  local names = {
    "plain.txt",
    "with space.txt",
    "ümlaut.txt",
    "$LIB_OPEN_LITERAL.txt",
    "%",
    "#",
    "#1",
    "note[1].txt",
    "{a,b}.txt",
    "~",
    "~x.txt",
    "PROGRA~1.txt",
    "`x`.txt",
    "it's (1) & 2.txt",
    "-x",
    "+x",
    "++enc=latin1",
    "+let g:lib_open_literal_ran = 1",
    " lead",
  }
  if not windows then
    vim.list_extend(names, {
      "*.txt",
      "a?b",
      "a|b",
      'say "x"',
      "<cword>",
      "%:h",
      "a\\b",
      "a\\ b",
      "two\nlet g:lib_open_literal_ran = 1",
      "trail ",
    })
  end
  for i, name in ipairs(names) do
    local fd = assert(uv.fs_open(root .. "/" .. name, "w", 420))
    uv.fs_write(fd, "file " .. i .. "\n")
    uv.fs_close(fd)
  end

  -- ── every command, relative and absolute ────────────────────────────
  local wins_after = { edit = 1, view = 1, split = 2, vsplit = 2, sview = 2, tabedit = 1, drop = 1 }
  for cmd, wins in pairs(wins_after) do
    for i, name in ipairs(names) do
      for how, path in pairs({ relative = name, absolute = root .. "/" .. name }) do
        clean()
        open(path, { cmd = cmd })
        local what = ("%s, %s %q"):format(cmd, how, name)
        eq(name_of(), root .. "/" .. name, what .. ": the buffer's name")
        eq(api.nvim_buf_get_lines(0, 0, 1, false)[1], "file " .. i, what .. ": its content")
        eq(#api.nvim_tabpage_list_wins(0), wins, what .. ": windows")
        eq(vim.bo.readonly, cmd == "view" or cmd == "sview", what .. ": readonly")
        api.nvim_buf_delete(0, { force = true })
      end
    end
  end
  for _, name in ipairs(names) do
    clean()
    local current = api.nvim_get_current_buf()
    open(name, { cmd = "badd", lnum = 1 })
    eq(api.nvim_get_current_buf(), current, "badd: the current buffer stays")
    local listed = false
    for _, b in ipairs(api.nvim_list_bufs()) do
      listed = listed or (vim.bo[b].buflisted and name_of(b) == root .. "/" .. name)
    end
    ok(listed, ("badd: %q is listed"):format(name))
  end
  eq(vim.g.lib_open_literal_ran, nil, "nothing in a name was run")

  -- ── names that are no relative path ─────────────────────────────────
  clean()
  open("libspec://a b/$LIB_OPEN_LITERAL")
  eq(api.nvim_buf_get_name(0), "libspec://a b/$LIB_OPEN_LITERAL", "a name with a scheme is kept")
  if windows then
    clean()
    open(((root .. "/plain.txt"):gsub("/", "\\")))
    eq(name_of(), root .. "/plain.txt", "backslashes and a drive")
  end

  -- Drives, UNC paths and either slash reach the command as they are.
  for _, path in ipairs({ [[C:\a\b]], "C:/a/b", [[\\server\share\f]], "//server/share/f" }) do
    local real, given = api.nvim_cmd, nil
    ---@diagnostic disable-next-line: duplicate-set-field
    api.nvim_cmd = function(cmd)
      given = cmd.args[1]
    end
    pcall(open, path)
    api.nvim_cmd = real
    eq(given, path, "an absolute path is passed on unchanged")
  end

  -- ── errors ──────────────────────────────────────────────────────────
  clean()
  vim.o.hidden = false
  api.nvim_buf_set_lines(0, 0, -1, false, { "unsaved" })
  local _, theirs = pcall(vim.cmd.edit, "plain.txt")
  local fine, ours = pcall(open, "plain.txt")
  eq(fine, false, "E37 is raised")
  eq(ours, theirs, "... with the message of vim.cmd.edit")
  ok(ours:find("E37", 1, true) ~= nil, "... which is E37")
  open("plain.txt", { bang = true })
  eq(name_of(), root .. "/plain.txt", "bang: opened all the same")

  local au = api.nvim_create_autocmd("BufReadPost", {
    pattern = "*note*",
    callback = function()
      error("from the autocommand")
    end,
  })
  fine, ours = pcall(open, "note[1].txt")
  api.nvim_del_autocmd(au)
  eq(fine, false, "an error in an autocommand is raised")
  ok(tostring(ours):find("from the autocommand", 1, true) ~= nil, "... with its text")

  for what, args in pairs({
    ["no path"] = {},
    ["an empty path"] = { "" },
    ["an unknown command"] = { "x", { cmd = "write" } },
  }) do
    fine, ours = pcall(open, args[1], args[2])
    ok(not fine and tostring(ours):find("open_literal:", 1, true) ~= nil, what .. " raises")
  end

  -- ── mods and cursor ─────────────────────────────────────────────────
  vim.o.hidden = true
  clean()
  vim.fn.writefile({ "one", "two", "three" }, root .. "/lines.txt")
  open("plain.txt")
  open("with space.txt")
  open("lines.txt", { mods = { keepalt = true, silent = true }, lnum = 2, col = 1 })
  eq(norm(vim.fn.bufname("#")), "plain.txt", "keepalt: the alternate file stays")
  eq(table.concat(api.nvim_win_get_cursor(0), ":"), "2:1", "the cursor is on the line and column")
  open("lines.txt", { cmd = "split", mods = { vertical = true }, lnum = 99 })
  eq(api.nvim_win_get_cursor(0)[1], 3, "a line behind the end is the last one")
  eq(vim.fn.winlayout()[1], "row", "vertical: side by side")

  -- ── drop ────────────────────────────────────────────────────────────
  clean()
  open("lines.txt")
  local first = api.nvim_get_current_win()
  open("plain.txt", { cmd = "split" })
  local second = api.nvim_get_current_win()
  open("lines.txt", { cmd = "drop", lnum = 3 })
  eq(api.nvim_get_current_win(), first, "drop: to the window that shows the file")
  eq(api.nvim_win_get_cursor(0)[1], 3, "drop: the cursor is set there")
  vim.cmd("tabnew")
  open("plain.txt", { cmd = "drop" })
  eq(api.nvim_get_current_win(), second, "drop: ... on another tab page as well")
  clean()
  vim.o.hidden = false
  api.nvim_buf_set_lines(0, 0, -1, false, { "unsaved" })
  open("plain.txt", { cmd = "drop" })
  eq(#api.nvim_tabpage_list_wins(0), 2, "drop: a buffer with changes stays in its window")
  eq(name_of(), root .. "/plain.txt", "drop: the file is in the new one")

  -- ── the places in lib.nvim ──────────────────────────────────────────
  vim.o.hidden = true
  local edit_in_window = require("lib.nvim.buf_win_tab.normal_buffer").edit_in_window
  local open_background = require("lib.nvim.buffer.open_background")
  for i, name in ipairs(names) do
    local path = root .. "/" .. name
    clean()
    local done, err = edit_in_window(api.nvim_get_current_win(), path)
    ok(done, ("edit_in_window, %q: %s"):format(name, tostring(err)))
    eq(name_of(), path, "edit_in_window opens the file named")
    for _, given in ipairs({ name, path }) do
      local added, buf = open_background(given)
      ok(added, ("open_background, %q: %s"):format(given, tostring(buf)))
      eq(name_of(buf), path, "open_background adds the file named")
      eq(api.nvim_buf_get_lines(buf, 0, 1, false)[1], "file " .. i, "... and loads it")
    end
  end
  do
    local real_home = vim.uv.os_homedir
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.uv.os_homedir = function()
      return root
    end
    local added, buf = open_background("~/$LIB_OPEN_LITERAL.txt")
    vim.uv.os_homedir = real_home
    ok(added, "open_background: ~/ is the home folder: " .. tostring(buf))
    eq(name_of(buf), root .. "/$LIB_OPEN_LITERAL.txt", "... and the rest is the name")
  end
  clean()
  require("lib.nvim.ui.kit.create_on_missing").open({ path = root .. "/with space.txt" })
  eq(name_of(), root .. "/with space.txt", "create_on_missing opens an existing file")

  local folder = root .. (windows and "/a folder" or "/a folder\nlet g:lib_open_literal_ran = 1")
  vim.fn.mkdir(folder)
  clean()
  open(folder .. "/f.txt")
  require("lib.nvim_usrcmds.actions").cwd_here()
  eq(norm(vim.fn.getcwd(0)), folder, "cwd_here goes to the folder named")
  eq(vim.g.lib_open_literal_ran, nil, "nothing in the folder's name was run")

  clean()
  vim.cmd.cd(vim.fn.fnameescape(before))
  vim.o.hidden, vim.env.LIB_OPEN_LITERAL = hidden, var
  vim.g.lib_open_literal_ran = nil
  for _, b in ipairs(api.nvim_list_bufs()) do
    local n = name_of(b)
    if n:sub(1, #root) == root or n:find("^libspec://") then
      pcall(api.nvim_buf_delete, b, { force = true })
    end
  end
  vim.fn.delete(root, "rf")
end
