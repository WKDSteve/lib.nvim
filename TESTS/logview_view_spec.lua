-- TESTS/logview_view_spec.lua -- the reading copy of a log as a view (lib.nvim.logview): the scratch
-- buffer, unfolding through lib.nvim.tree splices, the jumps, the filter and time range, and what a
-- plugin brings as the host (names, settings, actions of its own, the catalog of known messages).
--
-- Ported from casedesk.nvim's ui_logview_spec (the cases keep their text) with the host cases added.
-- The log is the invented fixture TESTS/fixtures/logview/browserstack-device.log. Keys are pressed for
-- real (buffer-local maps registered through lib.nvim.bindings.keymap).
---@diagnostic disable: need-check-nil, missing-fields, param-type-mismatch, duplicate-set-field

return function(H)
  local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local describe, it, assert = dofile(here .. "/support/busted_lite.lua")(H)

  local FIXTURE = (here:gsub("\\", "/")) .. "/fixtures/logview/browserstack-device.log"

  -- Nothing loads the view before somebody asks for it: not the aggregators, not the pure core.
  local preloaded = package.loaded["lib.nvim.logview.view"] ~= nil
  require("lib")
  require("lib.nvim")
  require("lib.lua.logview.doc")
  local lazy = preloaded or package.loaded["lib.nvim.logview.view"] == nil

  local logview = require("lib.nvim.logview")
  local doc_of = require("lib.lua.logview.doc")

  local notices = {}
  local saved_notify = vim.notify
  vim.notify = function(msg)
    notices[#notices + 1] = msg
  end

  ---@param path string
  ---@return string
  local function read(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
  end

  ---@param keys string
  local function press(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
  end

  ---@param buf integer
  ---@return string[]
  local function lines(buf)
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end

  --- Buffer line of the first row whose text contains `needle`.
  ---@param buf integer
  ---@param needle string
  ---@return integer
  local function line_of(buf, needle)
    for i, l in ipairs(lines(buf)) do
      if l:find(needle, 1, true) then
        return i
      end
    end
    error("no line with " .. needle)
  end

  --- The highlight groups on a buffer line (1-based).
  ---@param buf integer
  ---@param lnum integer
  ---@return table<string, true>
  local function groups(buf, lnum)
    local out = {}
    local marks = vim.api.nvim_buf_get_extmarks(
      buf,
      -1,
      { lnum - 1, 0 },
      { lnum - 1, -1 },
      { details = true }
    )
    for _, m in ipairs(marks) do
      if m[4].hl_group then
        out[m[4].hl_group] = true
      end
    end
    return out
  end

  local function reset()
    vim.cmd("silent! only")
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(b):find("://", 1, true) or vim.bo[b].buftype == "" then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
    notices = {}
  end

  ---@param view table
  ---@param path? string
  ---@param opts? table
  ---@return integer buf
  local function open(view, path, opts)
    path = path or FIXTURE
    local buf = view.open(doc_of.build(read(path), path), opts)
    return buf
  end

  describe("lib.nvim.logview", function()
    it("is loaded by nobody but its caller", function()
      assert.is_true(lazy, "an aggregator or the pure core loaded the view")
    end)

    it("opens a read-only logview buffer: a header and one row per entry", function()
      reset()
      local view = logview.create()
      local buf = open(view)
      assert.equals("logview", vim.bo[buf].filetype)
      assert.equals("nofile", vim.bo[buf].buftype)
      assert.is_false(vim.bo[buf].modifiable)
      assert.truthy(vim.api.nvim_buf_get_name(buf):find("logview://", 1, true))
      local l = lines(buf)
      assert.equals(12, #l)
      assert.truthy(
        l[1]:find("browserstack-device.log · BrowserStack · 16 lines → 11 entries", 1, true)
      )
      -- the original line number leads the row, then the fold mark, time, kind and text
      assert.equals(
        " 8 ▸ 07:59:21.516  REQ    GET /source → page source · 10 nodes (177 ms)",
        l[8]
      )
      assert.is_true(groups(buf, 8).LogviewLnum)
      assert.equals("LineNr", vim.api.nvim_get_hl(0, { name = "LogviewLnum" }).link)
    end)

    it("a merge names the log without a zone in a row under the header", function()
      reset()
      local dir = FIXTURE:match("^(.*)/")
      local docs = {}
      for i, name in ipairs({ "zone-agent-log4net.log", "zone-service-serilog.log" }) do
        docs[i] = doc_of.build(read(dir .. "/" .. name), dir .. "/" .. name)
      end
      local merged = require("lib.lua.logview.merge").build(docs)
      local l = lines(logview.create().open(merged, { tz = "utc" }))
      assert.equals(1 + 1 + 6 + 1, #l) -- header, zone row, entries, one gap
      assert.truthy(
        l[2]:find(
          "── no zone written: zone-agent-log4net read as +01:00 (assumed) ──",
          1,
          true
        )
      )
      assert.truthy(l[7]:find("08:44:58.604", 1, true))
      assert.truthy(l[8]:find("08:44:58.640", 1, true))
      assert.is_nil(vim.wo.statusline:find("without zone", 1, true))
    end)

    it("unfolds a page source in place and folds it back", function()
      reset()
      local buf = open(logview.create())
      local at = line_of(buf, "GET /source → page source · 10 nodes")
      vim.api.nvim_win_set_cursor(0, { at, 0 })
      press("<CR>")
      local l = lines(buf)
      assert.equals(12 + 6, #l)
      assert.truthy(l[at]:find("▾", 1, true))
      assert.truthy(
        l[at + 1]:find("10 nodes, 5 with text/id/description · showing 5 (labelled", 1, true)
      )
      assert.truthy(
        l[at + 3]:find('Button "Scan" #scan clickable focusable [800,400][1300,520]', 1, true)
      )
      -- the row after the unfolded body is the next entry, untouched
      assert.truthy(l[at + 7]:find("POST /element/42/click", 1, true))
      press("<CR>")
      assert.equals(12, #lines(buf))
      -- the next entry kept its highlights, and no empty mark is left of the deleted rows
      assert.is_true(groups(buf, at + 1).LogviewLnum, "next entry lost its line-number highlight")
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
        assert.is_false(m[2] == m[4].end_row and m[3] == m[4].end_col, "empty mark left behind")
      end
    end)

    it("zc on a body row folds its entry and puts the cursor on it", function()
      reset()
      local buf = open(logview.create())
      local at = line_of(buf, "GET /source → page source · 10 nodes")
      vim.api.nvim_win_set_cursor(0, { at, 0 })
      press("<CR>")
      vim.api.nvim_win_set_cursor(0, { at + 3, 0 })
      press("zc")
      assert.equals(12, #lines(buf))
      assert.equals(at, vim.api.nvim_win_get_cursor(0)[1])
    end)

    it("gs switches the page sources to the next mode, the folded ones too", function()
      reset()
      local buf = open(logview.create())
      local at = line_of(buf, "GET /source → page source · 10 nodes")
      vim.api.nvim_win_set_cursor(0, { at, 0 })
      press("<CR>")
      press("gs")
      local l = lines(buf)
      assert.equals(12 + 11, #l)
      assert.truthy(l[at + 1]:find("showing 10 (all;", 1, true))
      assert.truthy(notices[#notices]:find("page source: all", 1, true))
      press("<CR>")
      press("gs")
      press("<CR>")
      assert.truthy(lines(buf)[at + 1]:find("(clickable;", 1, true))
    end)

    it("]e and [e jump between error entries", function()
      reset()
      local buf = open(logview.create())
      vim.api.nvim_win_set_cursor(0, { 2, 0 })
      press("]e")
      local row = vim.api.nvim_win_get_cursor(0)[1]
      assert.truthy(lines(buf)[row]:find("error: unknown command", 1, true))
      press("]e")
      assert.equals(row, vim.api.nvim_win_get_cursor(0)[1])
      assert.truthy(notices[#notices]:find("no further error", 1, true))
      vim.api.nvim_win_set_cursor(0, { 12, 0 })
      press("[e")
      assert.equals(row, vim.api.nvim_win_get_cursor(0)[1])
    end)

    it("gO opens the original file at the entry's line, a body row at its own", function()
      reset()
      local view = logview.create()
      local buf = open(view)
      vim.api.nvim_win_set_cursor(0, { line_of(buf, "POST /element/42/click"), 0 })
      press("gO")
      assert.truthy(buf ~= vim.api.nvim_get_current_buf())
      assert.equals(FIXTURE, (vim.api.nvim_buf_get_name(0):gsub("\\", "/")))
      assert.equals(10, vim.api.nvim_win_get_cursor(0)[1])
      assert.is_true(view.goto_entry(buf, 1))
      local at = line_of(buf, "GET /source → page source · 4 nodes")
      vim.api.nvim_win_set_cursor(0, { at, 0 })
      press("<CR>")
      vim.api.nvim_win_set_cursor(0, { at + 2, 0 })
      -- without a host that knows sources, `gP` is the original too
      press("gP")
      assert.equals(13, vim.api.nvim_win_get_cursor(0)[1])
    end)

    it("gO opens a file whose name and folder begin with ` & ( ) ; ^", function()
      reset()
      local root = vim.fs.normalize(vim.fn.tempname() .. "-logview-names")
      vim.fn.mkdir(root, "p")
      root = vim.fs.normalize(vim.uv.fs_realpath(root), { expand_env = false })
      local view = logview.create()
      for i, c in ipairs({ "`", "&", "(", ")", ";", "^" }) do
        local dir = root .. "/" .. c .. "dir" .. i
        vim.fn.mkdir(dir, "p")
        -- a blank, so that an escaped argument differs from the name on every system
        local path = dir .. "/" .. c .. "name x.log"
        vim.fn.writefile(vim.fn.readfile(FIXTURE), path)
        vim.cmd("silent! only | enew!")
        -- as Windows writes it: the log is known with backslashes there
        local known = vim.fn.has("win32") == 1 and (path:gsub("/", "\\")) or path
        local buf = view.open(doc_of.build(read(path), known))
        vim.api.nvim_win_set_cursor(0, { line_of(buf, "POST /element/42/click"), 0 })
        -- Windows reads no such name from a command line with a backslash in it: the file has to reach
        -- the command as its name, not as an escaped argument.
        local real, edited = vim.api.nvim_cmd, nil
        H.with_patched(vim.api, "nvim_cmd", function(cmd, opts)
          if cmd.cmd == "edit" then
            edited = cmd.args[1]
          end
          return real(cmd, opts)
        end, function()
          press("gO")
        end)
        assert.equals(path, edited)
        assert.equals(path, (vim.api.nvim_buf_get_name(0):gsub("\\", "/")))
        assert.equals(10, vim.api.nvim_win_get_cursor(0)[1])
      end
      reset()
      vim.fn.delete(root, "rf")
    end)

    it("gives :edit forward slashes on Windows", function()
      reset()
      local view = logview.create()
      local real, edited = vim.api.nvim_cmd, nil
      H.with_patched(package.loaded, "lib.nvim.cross.platform.is_windows", function()
        return true
      end, function()
        H.with_patched(vim.api, "nvim_cmd", function(cmd, opts)
          if cmd.cmd == "edit" then
            edited = cmd.args[1] -- nothing is opened: only what the command is given counts
            return ""
          end
          return real(cmd, opts)
        end, function()
          view.open_original("C:\\logs\\`dir\\&name.log", 1)
        end)
      end)
      assert.equals("C:/logs/`dir/&name.log", edited)
      reset()
    end)

    it("shows an unknown file line by line and says so", function()
      reset()
      local view = logview.create()
      local buf = view.open(doc_of.build("plain line one\nplain line two", "notes.txt"))
      local l = lines(buf)
      assert.equals(3, #l)
      assert.truthy(l[1]:find("unknown format", 1, true))
      assert.truthy(l[3]:find("plain line two", 1, true))
      assert.truthy(notices[#notices]:find("format unknown", 1, true))
    end)

    it("starts with a filter and a time mode, and says what opens it again", function()
      reset()
      local view = logview.create()
      local buf = open(view, nil, { filter = "/source", tz = "relative" })
      local l = lines(buf)
      assert.equals(3, #l)
      assert.truthy(l[2]:find("GET /source", 1, true))
      local s = view.session_state(buf)
      assert.equals("relative", s.tz)
      assert.equals("/source", s.filter[1].term)
      press("g0")
      assert.equals(12, #lines(buf))
      assert.is_true(view.set_tz(buf, "utc"))
      assert.is_false(view.set_tz(buf, "moon"))
      local ok = view.set_range(buf, "+1s")
      assert.is_true(ok)
      assert.truthy(#lines(buf) < 12)
      view.clear_range(buf)
      assert.equals(12, #lines(buf))
    end)

    it("marks two entries at most and drops its state when the buffer is wiped", function()
      reset()
      local closed = {}
      local view = logview.create({
        on_close = function(buf)
          closed[#closed + 1] = buf
        end,
      })
      local buf = open(view)
      view.toggle_mark(buf, 1)
      view.toggle_mark(buf, 2)
      view.toggle_mark(buf, 3)
      local m = view.marked()
      assert.equals(2, #m)
      assert.equals(2, m[1].i)
      assert.truthy(notices[#notices]:find("two entries marked", 1, true))
      assert.truthy(type(view.state(buf)) == "table")
      vim.api.nvim_buf_delete(buf, { force = true })
      assert.is_nil(view.state(buf))
      assert.same({ buf }, closed)
      assert.equals(0, #view.marked())
    end)

    it("takes its names, settings and actions from the host", function()
      reset()
      local ran, first
      local view = logview.create({
        name = "demo",
        notify = "[demo]",
        filetype = "demolog",
        scheme = "demolog",
        hl = "Demolog",
        config = function()
          return { split = "below", time_mode = "relative", keys = { quit = false } }
        end,
        on_first_open = function(buf)
          first = buf
        end,
        actions = {
          shout = {
            default = "gX",
            desc = "say which buffer this is",
            run = function(buf)
              ran = buf
            end,
          },
          original = { default = "go" },
          -- nothing runs it: no key, not in the help
          idle = { default = "gI", desc = "an action without a body" },
        },
        order = { "shout", "idle", "nobody", "original", "help" },
      })
      local before = vim.api.nvim_get_current_win()
      local buf, win = open(view), vim.api.nvim_get_current_win()
      assert.equals("demolog", vim.bo[buf].filetype)
      assert.truthy(vim.api.nvim_buf_get_name(buf):find("demolog://", 1, true))
      assert.equals(buf, first)
      -- below the window it came from, on the time the settings name
      assert.truthy(
        vim.api.nvim_win_get_position(win)[1] > vim.api.nvim_win_get_position(before)[1]
      )
      assert.equals("relative", view.state(buf).tz)
      assert.is_true(groups(buf, 8).DemologLnum)
      assert.is_nil(groups(buf, 8).LogviewLnum)
      press("gX")
      assert.equals(buf, ran)
      ran = nil
      view.run("shout")
      assert.equals(buf, ran)
      assert.equals("gX", view.key("shout"))
      assert.equals("go", view.key("original"))
      assert.is_nil(view.key("quit"))
      press("g?")
      local help = notices[#notices]
      assert.truthy(help:find("say which buffer this is", 1, true))
      assert.falsy(help:find("an action without a body", 1, true))
      assert.is_nil(view.key("idle"))
      assert.equals("", vim.fn.maparg("gI", "n"))
      -- the help follows the host's order
      assert.truthy(
        help:find("say which buffer this is", 1, true) < help:find("jump to the original", 1, true)
      )
      assert.truthy(help:find("[demo]", 1, true) or help:find("reading copy keys", 1, true))
      -- another view knows nothing of this one's buffers
      assert.is_nil(logview.create().state(buf))
    end)

    it("shows what the host's catalog knows about an entry", function()
      reset()
      local view = logview.create({
        known = {
          load = function()
            return {
              {
                title = "unknown command",
                explain = "the driver is too old",
                severity = "high",
                links = {},
              },
            }, {}
          end,
          match = function(doc)
            local by_entry, count = {}, 0
            for i, e in ipairs(doc.entries) do
              if (e.text or ""):find("unknown command", 1, true) then
                by_entry[i], count = { 1 }, count + 1
              end
            end
            return { by_entry = by_entry, hits = {}, count = count }
          end,
          ref_lines = function()
            return { "seen in: an invented run" }
          end,
        },
      })
      local buf = open(view)
      vim.api.nvim_win_set_cursor(0, { 2, 0 })
      press("]k")
      local row = vim.api.nvim_win_get_cursor(0)[1]
      assert.truthy(lines(buf)[row]:find("unknown command", 1, true))
      assert.truthy(notices[#notices]:find("the driver is too old", 1, true))
      assert.truthy(notices[#notices]:find("seen in: an invented run", 1, true))
      assert.equals("unknown command", view.known_at(buf, row)[1].title)
      -- without a catalog the jump says so
      reset()
      open(logview.create())
      press("]k")
      assert.truthy(notices[#notices]:find("no entry of this log is in the catalog", 1, true))
    end)

    it("closes every reading copy of a view", function()
      reset()
      local view = logview.create()
      local buf = open(view)
      view.close_all()
      assert.is_false(vim.api.nvim_buf_is_valid(buf))
      assert.is_nil(view.find(FIXTURE))
    end)
  end)

  -- The original lines of an entry where a compose log interleaves its services (ported from
  -- casedesk.nvim's logview_own_lines_spec; the log is invented).
  local LOG = {
    "web-1  | 2026-05-06T19:27:54.000000000Z ERROR: Example.StoreException: no store", -- 1
    "db-1   | 2026-05-06T19:27:54.000000001Z ready for connections", -- 2
    "web-1  | 2026-05-06T19:27:54.000000002Z    at Example.Store.Open(String name)", -- 3
    "web-1  | 2026-05-06T19:27:54.000000003Z    at Example.Shop.Start(String name)", -- 4
    "db-1   | 2026-05-06T19:27:54.000000004Z checkpoint starting", -- 5
    "web-1  | 2026-05-06T19:27:54.000000005Z    at Example.Program.Main(String[] args)", -- 6
    "web-1  | 2026-05-06T19:27:55.000000000Z ERROR: second", -- 7
    "db-1   | 2026-05-06T19:27:55.000000001Z checkpoint complete", -- 8
    "web-1  | 2026-05-06T19:27:55.000000002Z ", -- 9: blank, still the entry of line 7
  }

  describe("lib.lua.logview.own_lines", function()
    local own = require("lib.lua.logview.own_lines")

    local function compose(list)
      return doc_of.build(table.concat(list, "\n"), "compose.log")
    end

    it("an interleaved entry has only its own lines", function()
      local doc = compose(LOG)
      assert.equals("docker", doc.format.id)
      assert.same({ 1, 6 }, { doc.entries[1].src, doc.entries[1].src_end })
      assert.same({ { 1, 1 }, { 3, 4 }, { 6, 6 } }, own.ranges(doc, doc.entries[1]))
      -- its only continuation is blank: the body does not hold it
      local second = doc.entries[4]
      assert.same({ 7, 9 }, { second.src, second.src_end })
      assert.same({ { 7, 7 } }, own.ranges(doc, second))
    end)

    it("a merged view asks the format of the entry's own log", function()
      local doc = compose(LOG)
      local e = vim.tbl_extend("force", doc.entries[1], { file = 2 })
      local merged = {
        format = { id = "merged" },
        files = { { format = {} }, { format = doc.format } },
        entries = { e },
      }
      assert.same({ { 1, 1 }, { 3, 4 }, { 6, 6 } }, own.ranges(merged, e))
      assert.same({ { 1, 6 } }, own.ranges(merged, vim.tbl_extend("force", e, { file = 1 })))
    end)

    it("a folded run holds the lines of its members", function()
      local function line(service, i, text)
        return ("%s  | 2026-05-06T19:27:54.%09dZ %s"):format(service, i, text)
      end
      local doc = compose({
        line("web-1", 1, "ERROR: gone"),
        line("web-1", 2, "   detail"),
        line("web-1", 3, "ERROR: gone"),
        line("db-1", 4, "ready"),
        line("web-1", 5, "   detail"),
      })
      local run = require("lib.lua.logview.collapse").run(doc.entries)[1]
      assert.equals(2, run.rep.n)
      assert.same({ { 1, 3 }, { 5, 5 } }, own.ranges(doc, run))
    end)

    it("every row of an unfolded stack trace has its own original line", function()
      local doc = compose(LOG)
      local part = doc.entries[1].body[1]
      assert.equals("stack", part.kind)
      local got = {}
      local function walk(list)
        for _, n in ipairs(list) do
          local name = n.label:match("Example%.(%a+%.%a+)%(")
          if name then
            got[name] = n.data.src
          end
          if n.children then
            n.children(n, walk)
          end
        end
      end
      walk(require("lib.nvim.logview.nodes").stack_children("e1", part, {}))
      assert.same({ ["Store.Open"] = 3, ["Shop.Start"] = 4, ["Program.Main"] = 6 }, got)
    end)
  end)

  reset()
  vim.notify = saved_notify
end
