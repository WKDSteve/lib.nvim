-- TESTS/move_buffer_to_tab_spec.lua — lib.nvim.buf_win_tab.{move_buffer_to_tab, open_in_tab}: the buffer moves, and
-- no buffer comes or goes with it.
--
-- The move used to sweep up every empty buffer without a name, the user's included, shown in a window or not; a
-- window or tab on such a buffer went with it.

return function(H)
  local eq, ok = H.eq, H.ok
  local api = vim.api
  local move = require("lib.nvim.buf_win_tab.move_buffer_to_tab")
  local open_in_tab = require("lib.nvim.buf_win_tab.open_in_tab")

  local had = {}
  for _, b in ipairs(api.nvim_list_bufs()) do
    had[b] = true
  end
  local listed = {}
  local start_buf = api.nvim_get_current_buf()
  local hidden, switchbuf = vim.o.hidden, vim.o.switchbuf
  -- the buffers of earlier specs must not be taken for the one to show instead
  for b in pairs(had) do
    listed[b] = vim.bo[b].buflisted
    vim.bo[b].buflisted = false
  end

  -- what the one window shows between the cases; it has a name, so no sweep takes it
  local base = api.nvim_create_buf(false, true)
  api.nvim_buf_set_name(base, vim.fn.tempname() .. "_base")
  had[base] = true

  local mine = {}
  ---@param name string|nil
  ---@param lines string[]|nil
  ---@return integer
  local function buf(name, lines)
    local b = api.nvim_create_buf(true, false)
    mine[#mine + 1] = b
    if name then
      api.nvim_buf_set_name(b, vim.fn.tempname() .. "_" .. name)
    end
    if lines then
      api.nvim_buf_set_lines(b, 0, -1, false, lines)
    end
    return b
  end

  ---@return string  the listed buffers, then per tab the buffers of its windows
  local function state()
    local bufs, tabs = {}, {}
    for _, b in ipairs(api.nvim_list_bufs()) do
      if not had[b] then
        bufs[#bufs + 1] = tostring(b)
      end
    end
    for _, t in ipairs(api.nvim_list_tabpages()) do
      local wins = {}
      for _, w in ipairs(api.nvim_tabpage_list_wins(t)) do
        wins[#wins + 1] = tostring(api.nvim_win_get_buf(w))
      end
      tabs[#tabs + 1] = "[" .. table.concat(wins, ",") .. "]"
    end
    return table.concat(bufs, " ") .. " | " .. table.concat(tabs, " ")
  end

  ---@param s string  `state()` with %1..%4 for the buffers
  local function want(s, ...)
    local bufs = { ... }
    return (s:gsub("%%(%d)", function(n)
      return tostring(bufs[tonumber(n)])
    end))
  end

  ---One window on `first`, and no buffer of a case before.
  local function fresh()
    vim.cmd("silent! tabonly!")
    vim.cmd("silent! only!")
    api.nvim_win_set_buf(0, base)
    for _, b in ipairs(mine) do
      pcall(api.nvim_buf_delete, b, { force = true })
    end
    mine = {}
  end

  ---The move, and what it may have put off.
  local function moved()
    move()
    vim.wait(20)
  end

  local passed, err = pcall(function()
    -- an empty buffer of the user, not shown
    fresh()
    local empty, b, a = buf(), buf("b"), buf("a", { "one", "two" })
    api.nvim_win_set_buf(0, b)
    api.nvim_win_set_buf(0, a)
    api.nvim_win_set_cursor(0, { 2, 1 })
    moved()
    eq(state(), want("%1 %2 %3 | [%2] [%3]", empty, b, a), "the user's empty buffer stays")
    eq(api.nvim_get_current_buf(), a, "the buffer is current in its new tab")
    eq(table.concat(api.nvim_win_get_cursor(0), ","), "2,1", "with the cursor where it was")
    eq(vim.bo[a].modified, true, "its unsaved text is still there")

    -- shown in the window beside, and that window stays too
    fresh()
    empty, a = buf(), buf("a")
    api.nvim_win_set_buf(0, empty)
    vim.cmd("vsplit")
    api.nvim_win_set_buf(0, a)
    moved()
    eq(state(), want("%1 %2 | [%1,%1] [%2]", empty, a), "a window on an empty buffer stays")

    -- in the window of the next tab, which the moved buffer takes over
    fresh()
    empty, b, a = buf(), buf("b"), buf("a")
    api.nvim_win_set_buf(0, b)
    api.nvim_win_set_buf(0, a)
    ok(open_in_tab(empty), "a tab on the empty buffer")
    vim.cmd("tabprevious")
    moved()
    eq(state(), want("%1 %2 %3 | [%2] [%3]", empty, b, a), "the next tab is used, its buffer stays")

    -- the empty one itself is moved
    fresh()
    b, empty = buf("b"), buf()
    api.nvim_win_set_buf(0, b)
    api.nvim_win_set_buf(0, empty)
    moved()
    eq(state(), want("%1 %2 | [%1] [%2]", b, empty), "an empty buffer can be moved")

    -- the alternate buffer goes in its place, not the first of the list
    fresh()
    local first
    first, b, a = buf("first"), buf("b"), buf("a")
    api.nvim_win_set_buf(0, first)
    api.nvim_win_set_buf(0, b)
    api.nvim_win_set_buf(0, a)
    moved()
    eq(state(), want("%1 %2 %3 | [%2] [%3]", first, b, a), "the alternate buffer takes the place")

    -- nothing else to show: no empty buffer is made, the old window closes
    fresh()
    a = buf("a")
    api.nvim_win_set_buf(0, a)
    moved()
    eq(state(), want("%1 | [%1]", a), "the only buffer: its old tab is gone, nothing is added")

    -- 'nohidden' and unsaved text in the window of the next tab: refused, and nothing has moved
    fresh()
    local unsaved
    b, a, unsaved = buf("b"), buf("a"), buf(nil, { "not saved" })
    api.nvim_win_set_buf(0, b)
    api.nvim_win_set_buf(0, a)
    ok(open_in_tab(unsaved), "a tab on the unsaved buffer")
    vim.cmd("tabprevious")
    local before = state()
    vim.o.hidden = false
    local went, why = pcall(move)
    vim.o.hidden = hidden
    eq(went, false, "the move over unsaved text is refused")
    ok(tostring(why):find("E37", 1, true), "with Neovim's reason: " .. tostring(why))
    eq(state(), before, "and everything is where it was")
    eq(api.nvim_get_current_buf(), a, "the tab it came from is current again")

    -- open_in_tab: a new tab also when the buffer is shown already and 'switchbuf' would go there
    fresh()
    a, b = buf("a"), buf("b")
    api.nvim_win_set_buf(0, a)
    vim.o.switchbuf = "useopen,usetab"
    local win = open_in_tab(a)
    eq(vim.o.switchbuf, "useopen,usetab", "'switchbuf' is as it was")
    eq(state(), want("%1 %2 | [%1] [%1]", a, b), "open_in_tab: a tab of its own")
    eq(win, api.nvim_get_current_win(), "open_in_tab: answers its window")
    vim.cmd("tabfirst")

    -- a tabline keeps the buffers of each tab from BufEnter: it must hear of it, also of the buffer that was current
    for _, b_new in ipairs({ a, b }) do
      local seen = {}
      local id = api.nvim_create_autocmd("BufEnter", {
        callback = function(args)
          seen[#seen + 1] = api.nvim_get_current_tabpage() .. ":" .. args.buf
        end,
      })
      open_in_tab(b_new)
      api.nvim_del_autocmd(id)
      eq(
        table.concat(seen, " "),
        api.nvim_get_current_tabpage() .. ":" .. b_new,
        "open_in_tab: BufEnter once, in the new tab"
      )
      vim.cmd("tabclose | tabfirst")
    end

    open_in_tab(b, { last = true })
    eq(state(), want("%1 %2 | [%1] [%1] [%2]", a, b), "open_in_tab: at the end")
    local none, reason = open_in_tab(99999)
    eq(none, nil, "open_in_tab: a buffer that does not exist")
    ok(type(reason) == "string", "open_in_tab: says why")
    eq(#api.nvim_list_tabpages(), 3, "open_in_tab: and leaves no tab")
  end)

  vim.o.hidden, vim.o.switchbuf = hidden, switchbuf
  fresh()
  if api.nvim_buf_is_valid(start_buf) then
    api.nvim_win_set_buf(0, start_buf)
  end
  api.nvim_buf_delete(base, { force = true })
  for b, was in pairs(listed) do
    if api.nvim_buf_is_valid(b) then
      vim.bo[b].buflisted = was
    end
  end
  if not passed then
    error(err, 0)
  end
end
