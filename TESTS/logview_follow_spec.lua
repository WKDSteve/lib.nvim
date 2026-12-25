-- TESTS/logview_follow_spec.lua -- a reading copy that follows a stream (lib.nvim.logview, `follow`) and
-- the control sequences taken out of it (lib.lua.logview.ansi): blocks cut anywhere, the limit in lines
-- and bytes with its row, batches, the cursor that follows only at the end. The streams are invented.
---@diagnostic disable: need-check-nil, missing-fields, param-type-mismatch, duplicate-set-field

return function(H)
  local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local describe, it, assert = dofile(here .. "/support/busted_lite.lua")(H)

  local ansi = require("lib.lua.logview.ansi")
  local logview = require("lib.nvim.logview")

  local ESC, BEL = string.char(27), string.char(7)
  local ST = ESC .. "\\"

  -- What a program writes for a terminal, each kind once.
  local TITLE = ESC .. "]0;a title nobody asked for" .. BEL
  local CLIPBOARD = ESC .. "]52;c;c3RvbGVu" .. ST
  local LINK = ESC .. "]8;;https://example.invalid/x" .. ST .. "a link" .. ESC .. "]8;;" .. ST
  local SAMPLE = table.concat({
    ESC .. "[31;1mred" .. ESC .. "[0m plain",
    TITLE .. "after the title",
    CLIPBOARD .. "after the clipboard",
    LINK .. " and its end",
    ESC .. "[2K" .. ESC .. "[1Gprogress 40 %\rprogress 80 %",
    ESC .. "(B" .. ESC .. "=keypad" .. ESC .. "P1$r0m" .. ST .. " dcs",
    "tab\there, bell" .. BEL .. " and back" .. string.char(8) .. "space",
    "grüße … 日本",
  }, "\n")
  local CLEAN = table.concat({
    "red plain",
    "after the title",
    "after the clipboard",
    "a link and its end",
    "progress 40 %progress 80 %",
    "keypad dcs",
    "tab\there, bell and backspace",
    "grüße … 日本",
  }, "\n")

  describe("lib.lua.logview.ansi", function()
    it("takes every control sequence out and keeps the text", function()
      assert.equals(CLEAN, ansi.strip(SAMPLE))
      assert.equals("nothing to do", ansi.strip("nothing to do"))
      assert.falsy(ansi.strip(SAMPLE):find("[%z\1-\8\11-\31\127]"))
    end)

    it("reads a sequence cut by the end of a block, wherever the cut is", function()
      for cut = 0, #SAMPLE do
        local stream = ansi.stream()
        local got = stream:feed(SAMPLE:sub(1, cut)) .. stream:feed(SAMPLE:sub(cut + 1))
        if got ~= CLEAN then
          error(("cut after byte %d: %s"):format(cut, vim.inspect(got)))
        end
      end
      -- and byte by byte
      local stream, parts = ansi.stream(), {}
      for i = 1, #SAMPLE do
        parts[i] = stream:feed(SAMPLE:sub(i, i))
      end
      assert.equals(CLEAN, table.concat(parts))
    end)

    it("ends a sequence that is never closed with its line", function()
      assert.equals("before\nnext line", ansi.strip("before" .. ESC .. "]0;no end\nnext line"))
      assert.equals("a\nb", ansi.strip("a" .. ESC .. "[31\nb"))
      local stream = ansi.stream()
      assert.equals("x", stream:feed("x" .. ESC .. "]52;c;"))
      assert.equals("", stream:feed("c3RvbGVu"))
      stream:reset()
      assert.equals("shown again", stream:feed("shown again"))
    end)

    it("reads a carriage return as the end of a line where it is asked to", function()
      local CR = string.char(13)
      local progress = "10%"
        .. CR
        .. "20%"
        .. CR
        .. "done"
        .. CR
        .. "\nnext"
        .. CR
        .. CR
        .. "\nlast"
      local want = "10%\n20%\ndone\nnext\n\nlast"
      -- without the option it goes like any other control
      assert.equals("10%20%done\nnext\nlast", ansi.strip(progress))
      assert.equals(want, ansi.stream({ cr_ends_line = true }):feed(progress))
      -- a block that ends between the carriage return and its line feed adds no empty line
      for cut = 0, #progress do
        local stream = ansi.stream({ cr_ends_line = true })
        local got = stream:feed(progress:sub(1, cut))
          .. stream:feed("")
          .. stream:feed(progress:sub(cut + 1))
        if got ~= want then
          error(("cut after byte %d: %s"):format(cut, vim.inspect(got)))
        end
      end
      -- inside a sequence it ends nothing, and a new stream owes no line feed
      local stream = ansi.stream({ cr_ends_line = true })
      assert.equals("ab", stream:feed("a" .. ESC .. "]0;ti" .. CR .. "tle" .. BEL .. "b"))
      assert.equals("\n", stream:feed(CR))
      stream:reset()
      assert.equals("\nx", stream:feed("\nx"))
    end)

    it("agrees with the container format on what that one knows", function()
      local docker = require("lib.lua.logview.formats.docker")
      local s = ESC .. "[31;1mred" .. ESC .. "[0m " .. ESC .. "[2Kx" .. ESC .. "]0;t" .. BEL
      assert.equals(docker.strip_ansi(s), ansi.strip(s))
    end)
  end)

  local notices = {}
  local saved_notify = vim.notify
  vim.notify = function(msg)
    notices[#notices + 1] = msg
  end

  ---@param buf integer
  ---@return string[]
  local function lines(buf)
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end

  local function reset()
    vim.cmd("silent! only")
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(b):find("://", 1, true) then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
    notices = {}
  end

  --- `n` lines of a stream, numbered from `from`.
  ---@param from integer
  ---@param n integer
  ---@return string
  local function numbered(from, n)
    local out = {}
    for i = from, from + n - 1 do
      out[#out + 1] = ("line %03d of the stream"):format(i)
    end
    return table.concat(out, "\n") .. "\n"
  end

  --- A view that shows every line of the numbered streams (they differ by a number only, which the view
  --- would fold into one run of repeats).
  ---@param host? table
  ---@return table
  local function each_line(host)
    host = host or {}
    host.config = function()
      return { collapse = false }
    end
    return logview.create(host)
  end

  describe("lib.nvim.logview follow", function()
    it("shows the blocks of a stream as lines, cut anywhere, without their sequences", function()
      reset()
      local f = logview.create().follow({ name = "stream/one" })
      assert.truthy(vim.api.nvim_buf_get_name(f.buf):find("logview://stream/one", 1, true))
      assert.equals(1, #lines(f.buf))
      -- an empty stream has no format yet: nothing is said about it
      assert.same({}, notices)
      local before = vim.fn.getreg('"')
      f.append("first li")
      f.append("ne\n" .. ESC .. "[3")
      f.append("1mred" .. ESC .. "[0m second" .. CLIPBOARD .. TITLE .. "\nthird without an e")
      f.flush()
      local l = lines(f.buf)
      assert.equals(3, #l)
      assert.truthy(l[2]:find("first line", 1, true))
      assert.truthy(l[3]:find("red second", 1, true))
      assert.equals(before, vim.fn.getreg('"'))
      assert.equals("", vim.o.titlestring)
      -- the line without an end waits for it, or for the end of the stream
      f.finish()
      l = lines(f.buf)
      assert.equals(4, #l)
      assert.truthy(l[4]:find("third without an e", 1, true))
      assert.falsy(table.concat(l, "\n"):find("[%z\1-\8\11-\31\127]"))
      f.append("too late\n")
      f.flush()
      assert.equals(4, #lines(f.buf))
    end)

    it("draws in batches, not once per block", function()
      reset()
      local draws = 0
      local view = each_line({
        on_changed = function()
          draws = draws + 1
        end,
      })
      local f = view.follow({ name = "stream/batch", batch_ms = 20 })
      local at_open = draws
      for i = 1, 200 do
        f.append(numbered(i, 1))
      end
      -- nothing is drawn while the blocks come in
      assert.equals(at_open, draws)
      assert.equals(1, #lines(f.buf))
      assert.is_true(vim.wait(3000, function()
        return #lines(f.buf) == 201
      end, 10))
      assert.equals(at_open + 1, draws)
      f.stop()
    end)

    it("keeps the last lines only and says how many it left out", function()
      reset()
      local f = each_line().follow({ name = "stream/lines", max_lines = 5 })
      f.append(numbered(1, 5))
      f.flush()
      assert.equals(6, #lines(f.buf))
      assert.falsy(table.concat(lines(f.buf), "\n"):find("left out", 1, true))
      f.append(numbered(6, 7))
      f.flush()
      local l = lines(f.buf)
      assert.equals(1 + 1 + 5, #l)
      assert.truthy(l[2]:find("… 7 earlier lines left out", 1, true))
      assert.truthy(l[2]:find("the view keeps the last 5 lines", 1, true))
      -- the kept lines carry the number they have in the stream
      assert.truthy(l[3]:find("^ *8 "))
      assert.truthy(l[3]:find("line 008", 1, true))
      assert.truthy(l[7]:find("^ *12 "))
      assert.same(
        { lines = 5, left_out_lines = 7 },
        { lines = f.stats().lines, left_out_lines = f.stats().left_out_lines }
      )
      f.stop()
    end)

    it("keeps no more bytes than its limit, and no endless line either", function()
      reset()
      local f = each_line().follow({ name = "stream/bytes", max_bytes = 100 })
      f.append(numbered(1, 20))
      f.flush()
      local s = f.stats()
      assert.truthy(s.bytes <= 100)
      assert.equals(20, s.lines + s.left_out_lines)
      assert.truthy(lines(f.buf)[2]:find("left out", 1, true))
      f.append(string.rep("x", 500))
      f.flush()
      assert.truthy(f.stats().bytes <= 501)
      assert.equals(1, f.stats().lines)
      f.stop()
    end)

    it("shows each step of a progress display as its own line", function()
      reset()
      local CR = string.char(13)
      local f = each_line().follow({ name = "stream/progress" })
      f.append("step 10%" .. CR .. "step 20%" .. CR)
      f.append("step 30%" .. CR)
      -- the block ends between the carriage return and its line feed
      f.append("\nall done" .. CR .. "\n")
      f.flush()
      local l = lines(f.buf)
      assert.equals(5, #l)
      assert.truthy(l[2]:find("step 10%", 1, true) and not l[2]:find("20", 1, true))
      assert.truthy(l[4]:find("step 30%", 1, true))
      assert.truthy(l[5]:find("all done", 1, true))
      assert.equals(4, f.stats().lines)
      f.stop()
    end)

    it("cuts an endless line between two characters, never inside one", function()
      reset()
      local f = each_line().follow({ name = "stream/utf8", max_bytes = 6 })
      local text = string.rep("日本", 4) -- 24 bytes, three a character
      -- blocks of four bytes end inside a character two times out of three
      for at = 1, #text, 4 do
        f.append(text:sub(at, at + 3))
      end
      f.finish()
      local kept = {}
      for _, line in ipairs(lines(f.buf)) do
        local body = line:match("[日本]+")
        if body then
          kept[#kept + 1] = body
          assert.equals(0, #body % 3)
          assert.truthy(vim.fn.strchars(body) * 3 == #body)
        end
      end
      assert.truthy(#kept >= 1)
      local s = f.stats()
      -- nothing is lost at a cut (each line counts one byte for its end)
      assert.equals(#text, s.bytes + s.left_out_bytes - s.lines - s.left_out_lines)
    end)

    it("takes a long line in many small blocks without joining it again for each", function()
      reset()
      local f =
        each_line().follow({ name = "stream/long", max_bytes = 8 * 1024 * 1024, batch_ms = 60000 })
      local block = string.rep("x", 16)
      local started = (vim.uv or vim.loop).hrtime()
      for _ = 1, 65536 do
        f.append(block)
      end
      f.append("\nshort\n")
      local ms = ((vim.uv or vim.loop).hrtime() - started) / 1e6
      -- joined once this takes a few hundredths of a second; joined per block it copies some 30 GiB
      if ms >= 4000 then
        error(("%d ms"):format(ms))
      end
      local s = f.stats()
      assert.equals(2, s.lines)
      assert.equals(16 * 65536 + 1 + 5 + 1, s.bytes)
      f.stop()
    end)

    it("follows with a cursor on the last row and leaves any other on its entry", function()
      reset()
      local view = each_line()
      local f = view.follow({ name = "stream/cursor", max_lines = 10 })
      f.append(numbered(1, 6))
      f.flush()
      -- the cursor was on the last row (the header alone): it follows
      assert.equals(7, vim.api.nvim_win_get_cursor(f.win)[1])
      f.append(numbered(7, 2))
      f.flush()
      assert.equals(9, vim.api.nvim_win_get_cursor(f.win)[1])
      -- on an entry in the middle it stays there, also when rows above fall out
      vim.api.nvim_win_set_cursor(f.win, { 7, 3 })
      assert.truthy(lines(f.buf)[7]:find("line 006", 1, true))
      f.append(numbered(9, 4))
      f.flush()
      local at = vim.api.nvim_win_get_cursor(f.win)
      assert.truthy(lines(f.buf)[at[1]]:find("line 006", 1, true))
      assert.truthy(at[1] ~= 7, "the rows above did not move")
      assert.equals(3, at[2])
      -- and when its entry is gone it does not jump to the end
      f.append(numbered(13, 30))
      f.flush()
      assert.truthy(vim.api.nvim_win_get_cursor(f.win)[1] < #lines(f.buf))
      f.stop()
    end)

    it("keeps what the reader unfolded, filtered and marked", function()
      reset()
      local view = logview.create()
      local f = view.follow({ name = "stream/compose.log" })
      f.append(table.concat({
        "web-1  | 2026-05-06T19:27:54.000000000Z ERROR: Example.StoreException: no store",
        "web-1  | 2026-05-06T19:27:54.000000002Z    at Example.Store.Open(String name)",
        "web-1  | 2026-05-06T19:27:54.000000003Z    at Example.Shop.Start(String name)",
        "db-1   | 2026-05-06T19:27:55.000000000Z ready for connections",
        "",
      }, "\n"))
      f.flush()
      assert.equals("docker", view.state(f.buf).doc.format.id)
      vim.api.nvim_set_current_win(f.win)
      vim.api.nvim_win_set_cursor(f.win, { 2, 0 })
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "mx", false)
      local unfolded = #lines(f.buf)
      assert.truthy(unfolded > 3)
      view.toggle_mark(f.buf, 2)
      f.append("db-1   | 2026-05-06T19:27:56.000000000Z checkpoint complete\n")
      f.flush()
      assert.equals(unfolded + 1, #lines(f.buf))
      assert.truthy(lines(f.buf)[3]:find("2 foreign frames", 1, true))
      assert.equals(2, vim.api.nvim_win_get_cursor(f.win)[1])
      assert.equals(2, view.marked()[1].i)
      view.state(f.buf).filter.stack = { { field = "text", mode = "substr", term = "checkpoint" } }
      f.append("db-1   | 2026-05-06T19:27:57.000000000Z checkpoint starting\n")
      f.flush()
      local l = lines(f.buf)
      assert.equals(3, #l)
      assert.truthy(l[2]:find("checkpoint complete", 1, true))
      assert.truthy(l[3]:find("checkpoint starting", 1, true))
      f.stop()
    end)

    it("shows what waited for its batch when it is stopped", function()
      reset()
      local f = each_line().follow({ name = "stream/stop", batch_ms = 60000 })
      f.append(numbered(1, 3))
      assert.equals(1, #lines(f.buf))
      f.stop()
      assert.equals(4, #lines(f.buf))
      f.append(numbered(4, 1))
      f.flush()
      assert.equals(4, #lines(f.buf))
    end)

    it("is not a file: no original to jump to, nothing to open again", function()
      reset()
      local view = each_line()
      local f = view.follow({ name = "stream/nofile" })
      f.append(numbered(1, 2))
      f.flush()
      vim.api.nvim_set_current_win(f.win)
      vim.api.nvim_win_set_cursor(f.win, { 2, 0 })
      local bufs = #vim.api.nvim_list_bufs()
      vim.api.nvim_feedkeys("gO", "mx", false)
      vim.api.nvim_feedkeys("gP", "mx", false)
      assert.equals(bufs, #vim.api.nvim_list_bufs())
      assert.equals(f.buf, vim.api.nvim_get_current_buf())
      assert.truthy(notices[#notices]:find("no original file", 1, true))
      assert.is_nil(view.session_state(f.buf))
      f.stop()
    end)

    it("gives the buffer to a second stream of the same name and tells the first", function()
      reset()
      local view = each_line()
      local closed = 0
      local one = view.follow({
        name = "stream/again",
        on_close = function()
          closed = closed + 1
        end,
      })
      one.append(numbered(1, 3))
      one.flush()
      local two = view.follow({ name = "stream/again" })
      assert.equals(one.buf, two.buf)
      assert.equals(1, closed)
      assert.equals(1, #lines(two.buf))
      one.append(numbered(4, 1))
      one.flush()
      assert.equals(1, #lines(two.buf))
      two.append(numbered(1, 1))
      two.flush()
      assert.equals(2, #lines(two.buf))
      vim.api.nvim_buf_delete(two.buf, { force = true })
      assert.equals(1, closed)
    end)

    it("tells who feeds it when the buffer goes, and starts or stops nothing itself", function()
      reset()
      local closed, host_closed = {}, {}
      local view = each_line({
        on_close = function(buf)
          host_closed[#host_closed + 1] = buf
        end,
      })
      local f = view.follow({
        name = "stream/close",
        on_close = function(buf)
          closed[#closed + 1] = buf
        end,
      })
      f.append(numbered(1, 3))
      f.flush()
      local buf = f.buf
      -- closing the window is not the end of the stream
      vim.cmd("new")
      vim.api.nvim_win_close(f.win, true)
      assert.same({}, closed)
      f.append(numbered(4, 1))
      f.flush()
      assert.equals(5, #lines(buf))
      vim.api.nvim_buf_delete(buf, { force = true })
      assert.same({ buf }, closed)
      assert.same({ buf }, host_closed)
      f.append(numbered(5, 1))
      f.flush()
      f.finish()
      assert.same({ buf }, closed)
      assert.is_nil(view.state(buf))
    end)
  end)

  reset()
  vim.notify = saved_notify
end
