-- TESTS/logview_views_spec.lua — lib.lua.logview beyond one file: the masked diff form
-- (`normalize`), several logs mixed by UTC time (`merge`), a time range (`range`) and the
-- timeline with its renderings (`timeline`, `export`). Ported from casedesk.nvim's
-- logview_normalize_spec, logview_merge_spec, logview_range_spec and logview_timeline_spec
-- (the pure parts); the cases keep their text.
--
-- The logs are invented (TESTS/fixtures/logview/): a gateway writing +02:00 and a file
-- service writing +00:00 (merge-*.log), a nightly import over midnight at +02:00
-- (twoday-import.log), a BrowserStack device log. A log of clocks without a date is built
-- here with a format of this spec (`CLOCK`), in the shape of a Tosca module log.
---@diagnostic disable: need-check-nil, missing-fields, param-type-mismatch, duplicate-set-field

return function(H)
  local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local describe, it, assert = dofile(here .. "/support/busted_lite.lua")(H)

  local shared = require("lib.lua.logview.formats.shared")
  local time = require("lib.lua.time.parse")

  local FIXTURES = (here:gsub("\\", "/")) .. "/fixtures/logview/"
  local GATEWAY = FIXTURES .. "merge-gateway.log"
  local FILESERVICE = FIXTURES .. "merge-fileservice.log"
  local TWODAY = FIXTURES .. "twoday-import.log"

  ---@param path string
  ---@return string
  local function read(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
  end

  --- A clock without a date (`8:10:00.000 | thread | [Info] Step:`), the message on the next line.
  ---@type Lib.Logview.Format
  local CLOCK = {
    id = "clock",
    label = "clock without a date",
    detect = function()
      return 1
    end,
    is_start = function(line)
      return line:find("^%d%d?:%d%d:%d%d%.%d+ |") ~= nil
    end,
    parse = function(raw, ctx)
      local e = {
        src = raw.src,
        src_end = raw.src_end,
        kind = "INF",
        level = "info",
        text = raw.cont[1] or raw.head,
      }
      shared.clock(e, raw.head:match("^(%S+)"), ctx)
      return e
    end,
  }

  --- The browserstack fixture as a doc (normalize).
  ---@return Lib.Logview.Doc
  local function fixture_doc()
    local path = FIXTURES .. "browserstack-device.log"
    return require("lib.lua.logview.doc").build(read(path), path)
  end

  local normalize = require("lib.lua.logview.normalize")

  describe("lib.lua.logview.normalize", function()
    describe("text", function()
      it("masks ids, dates, times and standalone numbers", function()
        assert.equals(
          "<date> <time> POST /element/<n>/click <id> took <n> ms",
          normalize.text(
            "2026-10-29 7:58:30:904 POST /element/42/click 0123456789abcdef0123456789abcdef01234567 took 177 ms"
          )
        )
        assert.equals(
          "id <id> at <time>",
          normalize.text("id 00000000-0000-0005-ffff-ffff0000002a at 07:59:21.516")
        )
        -- a number glued into a word is still a counter; a word of hex letters is not an id
        assert.equals("#btn_<n> deadbeef faced", normalize.text("#btn_42 deadbeef faced"))
      end)

      it("keeps the bounds verbatim unless asked to mask them", function()
        local row = 'Button "Scan" #scan clickable [800,400][1300,520]'
        assert.equals(row, normalize.text(row))
        assert.equals(
          'Button "Scan" #scan clickable <bounds>',
          normalize.text(row, { bounds = true })
        )
        -- several bounds on one line come back in their own places
        assert.equals("a [1,2][3,4] b [5,6][7,8]", normalize.text("a [1,2][3,4] b [5,6][7,8]"))
      end)

      it("leaves a mask out when switched off", function()
        assert.equals("Item 3 of 10", normalize.text("Item 3 of 10", { numbers = false }))
        assert.equals(
          "at 07:59:21.516",
          normalize.text("at 07:59:21.516", { times = false, numbers = false })
        )
      end)

      it("stays linear on a long run of digits and colons (SEC-32)", function()
        local s = string.rep("1:", 20000)
        local t0 = vim.uv.hrtime()
        normalize.text(s)
        assert.is_true((vim.uv.hrtime() - t0) / 1e6 < 2000)
      end)
    end)

    describe("entries", function()
      it("writes a page source one row per element, every element, indented", function()
        local doc = fixture_doc()
        local lines = normalize.entry_lines(doc.entries[7])
        assert.equals("REQ    GET /source → page source · <n> nodes (<n> ms)", lines[1])
        assert.truthy(
          vim.tbl_contains(lines, '        TextView "Inventory" #title [40,20][600,90]')
        )
        -- an element without a label is a row too (mode `all`)
        assert.truthy(vim.tbl_contains(lines, "          View [0,0][10,10]"))
      end)

      it("answers 'what changed after the click' as a small diff", function()
        local doc = fixture_doc()
        local before = table.concat(normalize.entry_lines(doc.entries[7]), "\n") .. "\n"
        local after = table.concat(normalize.entry_lines(doc.entries[9]), "\n") .. "\n"
        local d = vim.diff(before, after) --[[@as string]]
        assert.truthy(d:find('+        TextView "Home" #title', 1, true))
        assert.truthy(d:find('-          Button "Scan" #scan', 1, true))
        -- the head differs only in counts and times, which are masked
        assert.falsy(d:find("GET /source", 1, true))
      end)

      it("writes JSON as sorted path: value lines", function()
        local lines = normalize.json_lines({ b = { 1, "x" }, a = vim.NIL, c = { d = true } })
        assert.same({ "a: null", "b[1]: <n>", 'b[2]: "x"', "c.d: true" }, lines)
      end)

      it("writes a whole log one line per entry, without times", function()
        local lines = normalize.doc_lines(fixture_doc())
        assert.equals(11, #lines)
        assert.equals("REQ    POST /element/<n>/click → null (<n> ms)", lines[8])
      end)

      it("writes a stack trace's lines and a tree's rows by depth", function()
        local stack = {
          kind = "stack",
          label = "stack",
          src = 4,
          value = { lines = { "System.X: boom", "   at A.B()" } },
        }
        assert.same(
          { "  System.X: boom", "     at A.B()" },
          normalize.part_lines(stack, { numbers = false }, "  ")
        )
        local tree = {
          kind = "tree",
          label = "2 folders",
          src = 1,
          value = {
            {
              label = "C:/Tosca · 2",
              children = { { label = "a.dll  1.2" }, { label = "b.dll" } },
            },
            { label = "C:/Other · 0" },
          },
        }
        assert.same(
          { "C:/Tosca · <n>", "  a.dll  <n>.<n>", "  b.dll", "C:/Other · <n>" },
          normalize.part_lines(tree)
        )
      end)
    end)
  end)

  do
    ---@param path string
    ---@return Lib.Logview.Doc
    local function doc_of(path)
      return require("lib.lua.logview.doc").build(read(path), path)
    end

    --- UTC milliseconds of 2026-03-02 at h:m:s.ms.
    local function at(h, m, s, ms)
      return time.civil_ms(2026, 3, 2, h, m, s, ms)
    end

    describe("lib.lua.logview formats: time onto UTC", function()
      it("serilog text with an offset: t_ms is UTC, the shown time stays as written", function()
        local d = doc_of(GATEWAY)
        assert.equals(at(8, 0, 0, 0), d.entries[1].t_ms)
        assert.equals(120, d.entries[1].offset_min)
        assert.equals("10:00:00.000", d.entries[1].time)
      end)

      it("BrowserStack takes its time through the shared calendar arithmetic", function()
        local f = assert(io.open(FIXTURES .. "browserstack-device.log", "rb"))
        local text = f:read("*a")
        f:close()
        local d = require("lib.lua.logview.doc").build(text, "browserstack-device.log")
        local e = d.entries[1]
        local h, m, s, ms = e.time:match("^(%d+):(%d+):(%d+)%.(%d+)$")
        assert.truthy(h)
        -- the date of the fixture's first line
        local y, mo, dd = text:match("^(%d+)%-(%d+)%-(%d+)")
        assert.equals(
          time.civil_ms(
            tonumber(y),
            tonumber(mo),
            tonumber(dd),
            tonumber(h),
            tonumber(m),
            tonumber(s),
            tonumber(ms)
          ),
          e.t_ms
        )
        assert.is_nil(e.offset_min)
      end)

      it("a config format's time pattern keeps the zone it writes", function()
        local registry = require("lib.lua.logview.registry")
        local f = registry.resolve({ { id = "own", start = "^%d", time = "^(%S+)" } })[1]
        assert.equals("own", f.id)
        local e = f.parse(
          { src = 1, src_end = 1, head = "2026-03-02T10:00:00.250+02:00 hello", cont = {} },
          { filename = "own.log" }
        )
        assert.equals(at(8, 0, 0, 250), e.t_ms)
        assert.equals(120, e.offset_min)
        assert.equals("10:00:00.250", e.time)
      end)
    end)

    describe("lib.lua.logview.merge", function()
      local merge = require("lib.lua.logview.merge")

      it(
        "mixes two logs with different offsets by UTC, stable, the log of each entry kept",
        function()
          local d = merge.build({ doc_of(GATEWAY), doc_of(FILESERVICE) })
          local order = {}
          for i, e in ipairs(d.entries) do
            order[i] = d.files[e.file].tag .. ":" .. e.src
          end
          assert.same({
            "merge-gateway:1", -- 08:00:00.000 UTC
            "merge-fileservice:1", -- 08:00:00.500
            "merge-gateway:2", -- 08:00:01.500, same millisecond as the next: the first file first
            "merge-fileservice:2",
            "merge-fileservice:3", -- 08:19:59.900
            "merge-gateway:3", -- 08:20:00.000
            "merge-gateway:4",
          }, order)
          assert.equals(7, #d.entries)
          assert.equals(2, #d.files)
          assert.truthy(d.format.label:find("2 logs merged", 1, true))
          assert.is_true(d.format.has_levels)
          assert.truthy(d.path:find("merge(merge-gateway.log+merge-fileservice.log)", 1, true))
        end
      )

      it("an entry without a time stays behind the entry before it in its own log", function()
        local a = {
          path = "a.log",
          known = true,
          format = { label = "A" },
          lines = 3,
          bytes = 1,
          entries = {
            { src = 1, src_end = 1, kind = "", text = "a1", t_ms = 100 },
            { src = 2, src_end = 2, kind = "", text = "a2 (no time)" },
            { src = 3, src_end = 3, kind = "", text = "a3", t_ms = 300 },
          },
        }
        local b = {
          path = "b.log",
          known = true,
          format = { label = "B" },
          lines = 1,
          bytes = 1,
          entries = { { src = 1, src_end = 1, kind = "", text = "b1", t_ms = 200 } },
        }
        local d = merge.build({ a, b })
        local texts = {}
        for i, e in ipairs(d.entries) do
          texts[i] = e.text
        end
        assert.same({ "a1", "a2 (no time)", "b1", "a3" }, texts)
        assert.is_false(d.format.has_levels)
      end)

      --- A log of clocks without a date (the shape of ToscaModuleLogs.txt) with an entry at each clock.
      ---@param clocks string[]
      ---@return Lib.Logview.Doc
      local function module_log(clocks)
        local out = {}
        for k, c in ipairs(clocks) do
          out[#out + 1] = ("%s | Commander, Main Thread 1 | [Info] Demo.Step%d:"):format(c, k)
          out[#out + 1] = "step " .. k
          out[#out + 1] = ""
        end
        return require("lib.lua.logview.doc").build(
          table.concat(out, "\n"),
          "ToscaModuleLogs.txt",
          { formats = { CLOCK } }
        )
      end

      it("a clock without a date: the entry says so and keeps the clock, not a time", function()
        local d = module_log({ "8:10:00.000" })
        local e = d.entries[1]
        assert.is_false(e.dated)
        assert.equals((8 * 60 + 10) * 60000, e.clock_ms)
        assert.is_nil(e.t_ms)
        assert.is_true(doc_of(FILESERVICE).entries[1].dated)
      end)

      it("an undated log is put on the day of the earliest dated entry, by its clock", function()
        local d = merge.build({ doc_of(FILESERVICE), module_log({ "8:10:00.000", "8:20:30.000" }) })
        local order = {}
        for i, e in ipairs(d.entries) do
          order[i] = ("%d:%s"):format(e.file, e.text:sub(1, 12))
        end
        -- 08:10 between the file service's 08:00:01.5 and 08:19:59.9, 08:20:30 after it.
        local function index(prefix)
          for i, o in ipairs(order) do
            if o:find(prefix, 1, true) then
              return i
            end
          end
          error(prefix)
        end
        assert.is_true(index("1:Discovery") < index("2:step 1"))
        assert.is_true(index("2:step 1") < index("1:No connectio"))
        assert.is_true(index("1:No connectio") < index("2:step 2"))
        assert.equals(at(8, 10, 0, 0), d.entries[index("2:step 1")].t_ms)
        assert.same(
          { day_ms = at(0, 0, 0, 0), dated = true, files = { 2 }, entries = 2 },
          d.undated
        )
      end)

      it("an undated clock that jumps back past midnight goes on the next day", function()
        local d =
          merge.build({ doc_of(FILESERVICE), module_log({ "23:59:00.000", "0:01:00.000" }) })
        local late, early
        for _, e in ipairs(d.entries) do
          if e.file == 2 and e.clock_ms == (23 * 60 + 59) * 60000 then
            late = e
          end
          if e.file == 2 and e.clock_ms == 60000 then
            early = e
          end
        end
        assert.equals(at(23, 59, 0, 0), late.t_ms)
        assert.equals(at(23, 59, 0, 0) + 2 * 60000, early.t_ms)
        -- Last in the merge: after every entry of 2026-03-02's dated log.
        assert.equals(early, d.entries[#d.entries])
      end)

      it("no undated entry, no `undated`; no dated log at all puts them on 1970-01-01", function()
        assert.is_nil(merge.build({ doc_of(FILESERVICE), doc_of(GATEWAY) }).undated)
        local d = merge.build({ module_log({ "9:00:00.000" }), module_log({ "8:00:00.000" }) })
        assert.same({ day_ms = 0, dated = false, files = { 1, 2 }, entries = 2 }, d.undated)
        assert.equals(2, d.entries[1].file)
      end)

      it(
        "place_alone: a single undated log on day 0 by its clock, the next day past midnight",
        function()
          local d = module_log({ "23:59:00.000", "0:01:00.000" })
          assert.same(
            { day_ms = 0, dated = false, files = { 1 }, entries = 2 },
            merge.place_alone(d)
          )
          assert.same(d.undated, merge.place_alone(d)) -- again: the same
          assert.equals((23 * 60 + 59) * 60000, d.entries[1].t_ms)
          assert.equals(24 * 60 * 60000 + 60000, d.entries[2].t_ms)
          -- a dated log stays untouched
          local dated = doc_of(FILESERVICE)
          local t = dated.entries[1].t_ms
          assert.is_nil(merge.place_alone(dated))
          assert.equals(t, dated.entries[1].t_ms)
        end
      )

      it("a log placed alone merges as before: on the day of the dated log", function()
        local undated = module_log({ "8:10:00.000", "8:20:30.000" })
        merge.place_alone(undated)
        local d = merge.build({ doc_of(FILESERVICE), undated })
        assert.equals(at(8, 10, 0, 0), undated.entries[1].t_ms)
        assert.same(
          { day_ms = at(0, 0, 0, 0), dated = true, files = { 2 }, entries = 2 },
          d.undated
        )
      end)

      describe("a log that writes no zone", function()
        local AGENT = FIXTURES .. "zone-agent-log4net.log" -- log4net: no zone
        local SERVICE = FIXTURES .. "zone-service-serilog.log" -- Serilog text: +01:00

        ---@param d Lib.Logview.Doc
        ---@return string[]  `file:line` in the order of the merge
        local function order_of(d)
          local out = {}
          for i, e in ipairs(d.entries) do
            out[i] = e.file .. ":" .. e.src
          end
          return out
        end

        --- UTC milliseconds of 2026-12-14 at h:m:s.ms.
        local function dec(h, m, s, ms)
          return time.civil_ms(2026, 12, 14, h, m, s, ms)
        end

        --- An invented log: `stamps` as `shared.time` reads them.
        ---@param path string
        ---@param stamps string[]
        ---@param media? boolean
        ---@return Lib.Logview.Doc
        local function log(path, stamps, media)
          local entries = {}
          for i, stamp in ipairs(stamps) do
            local e = { src = i, src_end = i, kind = "", text = stamp }
            shared.time(e, stamp)
            entries[i] = e
          end
          return {
            path = path,
            known = true,
            format = { label = "invented", media = media },
            lines = #stamps,
            bytes = 0,
            entries = entries,
          }
        end

        it("stands beside a log with one: log4net and Serilog text of one machine", function()
          local d = merge.build({ doc_of(AGENT), doc_of(SERVICE) })
          assert.same({ "2:1", "1:1", "2:2", "2:3", "1:2", "2:4" }, order_of(d))
          local e = d.entries[5]
          assert.equals(dec(8, 44, 58, 640), e.t_ms)
          assert.equals(60, e.offset_min)
          assert.is_true(e.zone_assumed)
          assert.equals("09:44:58.640", e.time) -- as written
          assert.same(
            { logs = { { file = 1, offset_min = 60, by = "assumed" } }, offsets = { 60 } },
            d.zoneless
          )
          assert.equals(
            "no zone written: zone-agent-log4net read as +01:00 (assumed)",
            merge.zone_text(d)
          )
          assert.equals(
            "nicht angegeben: zone-agent-log4net gelesen als +01:00 (angenommen)",
            merge.zone_text(d, "de")
          )
        end)

        it("a given zone wins, and merging the same docs again does not add up", function()
          local docs = { doc_of(AGENT), doc_of(SERVICE) }
          merge.build(docs)
          local d = merge.build(docs, { zones = { [AGENT] = -300 } })
          assert.equals(dec(12, 5, 2, 311), docs[1].entries[1].t_ms)
          assert.equals(
            "no zone written: zone-agent-log4net read as -05:00 (given)",
            merge.zone_text(d)
          )
          merge.build(docs)
          assert.equals(dec(6, 5, 2, 311), docs[1].entries[1].t_ms)
          -- read alone afterwards: as written again
          merge.place_alone(docs[1])
          assert.equals(dec(7, 5, 2, 311), docs[1].entries[1].t_ms)
          assert.is_nil(docs[1].entries[1].offset_min)
        end)

        it("two offsets are no answer (two machines, summer time): as written, and said", function()
          local agent = log("agent.log", { "2026-10-25 02:30:00" })
          for _, others in ipairs({
            { log("a.log", { "2026-10-25 02:00:00 +02:00", "2026-10-25 02:10:00 +01:00" }) },
            {
              log("a.log", { "2026-10-25 02:00:00 +02:00" }),
              log("b.log", { "2026-10-25 02:10:00 +01:00" }),
            },
          }) do
            local d = merge.build({ agent, unpack(others) })
            assert.equals(time.civil_ms(2026, 10, 25, 2, 30, 0, 0), agent.entries[1].t_ms)
            assert.is_nil(agent.entries[1].offset_min)
            assert.equals(
              "no zone written: agent read as UTC (the other logs write +01:00, +02:00)",
              merge.zone_text(d)
            )
          end
        end)

        it("Z says nothing about the machine's clock, +00:00 does", function()
          local agent = log("agent.log", { "2026-12-14 09:00:00" })
          local events = log("events.log", { "2026-12-14 08:00:00Z" })
          local d = merge.build({ agent, events, log("svc.log", { "2026-12-14 09:00:00 +01:00" }) })
          assert.equals(dec(8, 0, 0, 0), agent.entries[1].t_ms)
          assert.same({ 60 }, d.zoneless.offsets)
          d = merge.build({ agent, events })
          assert.equals(dec(9, 0, 0, 0), agent.entries[1].t_ms)
          assert.equals(
            "no zone written: agent read as UTC (the other logs write UTC)",
            merge.zone_text(d)
          )
          d = merge.build({
            agent,
            log("svc.log", { "2026-12-14 09:00:00 +01:00" }),
            log("utc.log", { "2026-12-14 08:00:00 +00:00" }),
          })
          assert.equals("none", d.zoneless.logs[1].by)
        end)

        it("a log that writes a zone on some lines is read on its own one", function()
          local mixed = log("mixed.log", { "2026-12-14 10:00:00 +02:00", "2026-12-14 10:00:01" })
          merge.build({ mixed, log("svc.log", { "2026-12-14 09:00:00 +01:00" }) })
          assert.equals(dec(8, 0, 1, 0), mixed.entries[2].t_ms)
        end)

        it("nothing is said when every log writes a zone, or none does", function()
          assert.is_nil(merge.build({ doc_of(SERVICE), doc_of(GATEWAY) }).zoneless)
          local d = merge.build({ doc_of(AGENT), log("b.log", { "2026-12-14 09:00:00" }) })
          assert.is_nil(d.zoneless)
          assert.is_nil(merge.zone_text(d))
        end)

        it("screenshots follow the logs, are no evidence, and get no row when left", function()
          local shots = log("shots", { "2026-12-14 09:00:00", "2026-12-14 09:00:00 +05:00" }, true)
          local agent = log("agent.log", { "2026-12-14 09:00:00" })
          local svc = log("svc.log", { "2026-12-14 09:00:00 +01:00" })
          merge.build({ agent, svc, shots })
          assert.equals(dec(8, 0, 0, 0), agent.entries[1].t_ms)
          assert.equals(dec(8, 0, 0, 0), shots.entries[1].t_ms)
          local d = merge.build({ svc, log("x.log", { "2026-12-14 09:00:00 +02:00" }), shots })
          assert.is_nil(d.zoneless)
        end)

        it("a clock without a date gets the zone too, on the day it had there", function()
          -- 23:30 UTC on 2026-03-01 is 00:30 on 2026-03-02 at +01:00.
          local svc = log("svc.log", { "2026-03-02 00:30:00 +01:00" })
          local undated = module_log({ "0:40:00.000", "8:10:00.000" })
          local d = merge.build({ svc, undated })
          assert.equals(at(0, 40, 0, 0) - 3600000, undated.entries[1].t_ms)
          assert.equals(at(7, 10, 0, 0), undated.entries[2].t_ms)
          assert.equals(at(0, 0, 0, 0), d.undated.day_ms)
          -- without a date anywhere a zone changes nothing
          d = merge.build({ undated }, { zones = { ["*"] = 60 } })
          assert.equals(40 * 60000, undated.entries[1].t_ms)
          assert.is_nil(d.zoneless)
        end)

        it("shared.clock: a clock whose text has no zone claims none", function()
          local e = {}
          shared.clock(e, "8:10:00.000", { filename = "Log_20261214.txt" })
          assert.is_true(e.dated)
          assert.is_nil(e.offset_min)
        end)

        it("parse_zones: one zone for all, or by name; what it cannot use, it says", function()
          local docs = {
            log("C:/x/Agent.log", { "2026-12-14 09:00:00" }),
            log("C:/x/Agent-old.log", { "2026-12-14 09:00:00" }),
            log("C:/x/Service.log", { "2026-12-14 09:00:00 +01:00" }),
          }
          local function ok(text)
            local zones, err = merge.parse_zones(text, docs)
            assert.is_nil(err)
            return zones
          end
          local function err(text, list)
            local zones, e = merge.parse_zones(text, list or docs)
            assert.is_nil(zones)
            return e
          end
          assert.same({ ["*"] = 60 }, ok("+01:00"))
          assert.same({ ["*"] = -330 }, ok("-5:30"))
          assert.same({ ["*"] = 0 }, ok("utc"))
          assert.same({ ["C:/x/Agent.log"] = 60 }, ok("agent=+0100"))
          assert.same(
            { ["C:/x/Agent.log"] = 60, ["C:/x/Agent-old.log"] = 0 },
            ok("Agent.log = +1, old=Z")
          )
          assert.truthy(err("agen=+1"):find("names several logs: Agent, Agent-old", 1, true))
          assert.truthy(err("nope=+1"):find("no log of the merge is named nope", 1, true))
          assert.truthy(err("service=+2"):find("Service has no time without a zone", 1, true))
          for _, bad in ipairs({ "agent", "+130", "+15:00", "+01:60", "agent=", "agent=CET" }) do
            assert.truthy(err(bad):find("not a zone", 1, true), bad)
          end
          assert.truthy(err("=+1"):find("no log named", 1, true))
          assert.truthy(err(" , "):find("no zone given", 1, true))
          assert.truthy(
            err("+1", { module_log({ "8:10:00.000" }) }):find("no log has a date", 1, true)
          )
        end)

        it("the export names the zone in its head", function()
          local d = merge.build({ doc_of(AGENT), doc_of(SERVICE) })
          local text = table.concat(require("lib.lua.logview.export").document(d, {}), "\n")
          assert.truthy(
            text:find(
              "| Zeitzone | nicht angegeben: zone-agent-log4net gelesen als +01:00",
              1,
              true
            ),
            text
          )
        end)
      end)

      it("tags: the name without extension, cut, numbered when two read the same", function()
        assert.same(
          { "1:svc", "2:svc", "other" },
          merge.tags({ "x/svc.log", "y/svc.txt", "other.log" })
        )
        local long = merge.tags({ string.rep("ä", 40) .. ".log" })[1]
        assert.equals(merge.TAG_WIDTH, vim.fn.strchars(long))
        assert.truthy(long:find("…$"))
      end)

      it("a run of repeats never spans two logs", function()
        local collapse = require("lib.lua.logview.collapse")
        local e1 =
          { src = 1, src_end = 1, kind = "INF", level = "info", text = "Heartbeat", file = 1 }
        local e2 =
          { src = 1, src_end = 1, kind = "INF", level = "info", text = "Heartbeat", file = 2 }
        local _, runs = collapse.run({ e1, e2 })
        assert.equals(0, runs)
      end)
    end)
  end

  do
    local range = require("lib.lua.logview.range")

    ---@return Lib.Logview.Doc
    local function doc()
      return require("lib.lua.logview.doc").build(read(TWODAY), "twoday-import.log")
    end

    --- The earliest time of the entries (the base of the relative clock).
    ---@param entries Lib.Logview.Entry[]
    ---@return integer|nil
    local function base_of(entries)
      local base
      for _, e in ipairs(entries) do
        if e.t_ms and (not base or e.t_ms < base) then
          base = e.t_ms
        end
      end
      return base
    end

    --- The positions in the doc a range text keeps, read in `mode`.
    ---@param d Lib.Logview.Doc
    ---@param s string
    ---@param mode? string
    ---@param cursor? integer  position of the entry under the cursor
    ---@param marks? integer[]  positions of the marked entries
    ---@return integer[]|nil kept
    ---@return string|nil err
    local function kept(d, s, mode, cursor, marks)
      mode = mode or "original"
      local base = base_of(d.entries)
      local marked
      if marks then
        marked = {}
        for k, p in ipairs(marks) do
          marked[k] = d.entries[p]
        end
      end
      local ctx = range.context(d.entries, mode, base, cursor and d.entries[cursor], marked)
      local r, err = range.parse(s, ctx)
      if not r then
        return nil, err
      end
      local items = {}
      for i, e in ipairs(d.entries) do
        items[i] = { pos = i, e = e }
      end
      local out = {}
      for k, item in ipairs((range.apply(items, r, base))) do
        out[k] = item.pos
      end
      return out
    end

    describe("logview.core.range: parse and apply", function()
      local d = doc()

      it("the fixture is eight entries at +02:00 over two days", function()
        assert.equals(8, #d.entries)
        assert.equals(120, d.entries[1].offset_min)
        assert.equals(time.civil_ms(2026, 3, 2, 20, 30), d.entries[1].t_ms)
      end)

      it("24:00-25:00 is the first hour of the next day; the end is exclusive", function()
        assert.same({ 4, 5, 6 }, kept(d, "24:00-25:00"))
        assert.same({ 7, 8 }, kept(d, "25:00-"))
      end)

      it("reads the clock of the mode: in UTC the same hour holds other entries", function()
        assert.same({ 4, 5, 6 }, kept(d, "22:00-23:00", "utc"))
        assert.same({ 8 }, kept(d, "24:00-25:00", "utc"))
      end)

      it("an end before the start is on the next day", function()
        assert.same({ 2, 3, 4, 5, 6 }, kept(d, "23:00-01:00"))
      end)

      it("dates, a whole day, open sides and the other separators", function()
        assert.same({ 4, 5, 6, 7, 8 }, kept(d, "2026-03-03"))
        assert.same({ 5, 6 }, kept(d, "2026-03-03T00:30 .. 2026-03-03 01:00"))
        assert.same({ 5, 6 }, kept(d, "2026-03-03 00:30-2026-03-03 01:00"))
        -- a clock beside a date stands on that date's day
        assert.same({ 2, 3, 4, 5, 6 }, kept(d, "2026-03-02 23:00-01:00"))
        assert.same({ 4, 5, 6 }, kept(d, "2026-03-03 00:00..01:00"))
        assert.same({ 2, 3, 4, 5, 6 }, kept(d, "23:00 .. 2026-03-03 01:00"))
        assert.same({ 6, 7, 8 }, kept(d, "00:50 .. 2026-03-03 02:30"))
        assert.same({ 1 }, kept(d, "-23:00"))
        assert.same({ 4, 5, 6 }, kept(d, "24:00 – 25:00"))
        assert.same({ 4, 5, 6 }, kept(d, "24:00 bis 25:00"))
        assert.same({ 7, 8 }, kept(d, "25:00"), "a single time is open at the end")
        assert.same({ 6, 7, 8 }, kept(d, "24:59:59.999-"))
      end)

      it("from the entry under the cursor: +, -, ± and compound durations", function()
        assert.same({ 3, 4, 5 }, kept(d, "+1h", nil, 3))
        assert.same({ 5 }, kept(d, "-30m", nil, 5))
        assert.same({ 5, 6 }, kept(d, "±20m", nil, 5))
        assert.same({ 5, 6 }, kept(d, "+-20m", nil, 5))
        assert.same({ 3, 4, 5, 6 }, kept(d, "+1h5m", nil, 3))
        local none, err = kept(d, "+1h")
        assert.is_nil(none)
        assert.matches("cursor has no time", err)
        -- Ten years at most: more is a typo (and a timeline of 10^17 columns).
        assert.is_truthy(kept(d, ("+%dd"):format(range.MAX_DURATION_DAYS), nil, 3))
        for _, s in ipairs({ "+9999999d", "±99999999999999999999d", "-3651d" }) do
          none, err = kept(d, s, nil, 3)
          assert.is_nil(none, s)
          assert.matches("at most 3650 days", err, 1, true)
        end
      end)

      it("m: between the two marked entries, both kept", function()
        assert.same({ 2, 3, 4 }, kept(d, "m", nil, nil, { 4, 2 }))
        local none, err = kept(d, "m", nil, nil, { 4 })
        assert.is_nil(none)
        assert.matches("mark two entries", err)
      end)

      it("relative counts from the first entry and takes no dates", function()
        assert.same({ 2, 3 }, kept(d, "00:30-01:30", "relative"))
        local none, err = kept(d, "2026-03-03", "relative")
        assert.is_nil(none)
        assert.matches("no dates", err)
      end)

      it("says what is wrong", function()
        local cases = {
          { "lunch", "cannot read" },
          { "10:61-11:00", "invalid time" },
          { "2026-02-30", "invalid date" },
          { "2026-03-03 01:00..2026-03-03 00:30", "not after its start" },
          { ("1"):rep(range.MAX_TEXT + 1), "at most" },
          { "  ", "empty" },
        }
        for _, c in ipairs(cases) do
          local none, err = kept(d, c[1])
          assert.is_nil(none, c[1])
          assert.matches(c[2], err, 1, true)
        end
        local r, err = range.parse("10:00-11:00", { mode = "local" })
        assert.is_nil(r)
        assert.matches("time mode", err)
        r, err = range.parse("10:00-11:00", { mode = "utc" })
        assert.is_nil(r)
        assert.matches("no entry with a time", err)
      end)

      it("labels: the date once on the same day, open sides, relative", function()
        local ctx = range.context(d.entries, "original", d.entries[1].t_ms)
        assert.equals("2026-03-03 00:00 – 01:00", range.label(range.parse("24:00-25:00", ctx)))
        assert.equals(
          "2026-03-02 23:00 – 2026-03-03 01:00",
          range.label(range.parse("23:00-01:00", ctx))
        )
        assert.equals(
          "from 2026-03-03 00:59:59.999",
          range.label(range.parse("24:59:59.999-", ctx))
        )
        assert.equals("until 2026-03-02 23:00", range.label(range.parse("-23:00", ctx)))
        local rel = range.context(d.entries, "relative", d.entries[1].t_ms)
        assert.equals("+00:30:00 – +1d 02:00:00", range.label(range.parse("00:30-26:00", rel)))
      end)

      it("entries without a time stay only between two timed entries inside", function()
        local function e(t)
          return { e = { t_ms = t, kind = "", text = "", src = 1, src_end = 1 } }
        end
        local items = { e(nil), e(10), e(nil), e(20), e(nil), e(40), e(nil) }
        local r = { from = 5, to = 30, mode = "utc", text = "" }
        local out, stats = range.apply(items, r, nil)
        assert.same({ items[2], items[3], items[4] }, out)
        assert.same({ timed_out = 1, untimed_kept = 1, untimed_dropped = 3 }, stats)
      end)

      it(
        "an open side keeps the entries without a time beyond the last (first) timed one",
        function()
          local function e(t)
            return { e = { t_ms = t, kind = "", text = "", src = 1, src_end = 1 } }
          end
          -- A stack trace at the end of the log, kept with `10:00-`.
          local items = { e(nil), e(10), e(nil), e(20), e(nil), e(nil) }
          local out, stats = range.apply(items, { from = 15, mode = "utc", text = "" }, nil)
          assert.same({ items[4], items[5], items[6] }, out)
          assert.same({ timed_out = 1, untimed_kept = 2, untimed_dropped = 2 }, stats)
          -- And the lines before the first timed entry with an open start (`-00:15`);
          -- items[3] is followed by one outside.
          out = range.apply(items, { to = 15, mode = "utc", text = "" }, nil)
          assert.same({ items[1], items[2] }, out)
          -- A closed side still drops them.
          out = range.apply(items, { from = 15, to = 30, mode = "utc", text = "" }, nil)
          assert.same({ items[4] }, out)
          -- Nothing timed inside: an open side keeps nothing either.
          out = range.apply(items, { from = 25, mode = "utc", text = "" }, nil)
          assert.same({}, out)
        end
      )

      it("a folded run is kept when its span overlaps", function()
        local run = {
          e = {
            t_ms = 10,
            kind = "",
            text = "",
            src = 1,
            src_end = 3,
            rep = { n = 3, first = 1, t_first = 10, t_last = 50, members = { 1, 2, 3 } },
          },
        }
        local inside = range.apply({ run }, { from = 40, to = 60, mode = "utc", text = "" })
        assert.equals(1, #inside)
        local outside = range.apply({ run }, { from = 51, mode = "utc", text = "" })
        assert.equals(0, #outside)
      end)
    end)
  end

  do
    local timeline = require("lib.lua.logview.timeline")

    ---@param path string
    ---@return Lib.Logview.Doc
    local function doc_of(path)
      return require("lib.lua.logview.doc").build(read(path), path:match("[^/]+$"))
    end

    ---@param entries Lib.Logview.Entry[]
    ---@return { pos: integer, e: Lib.Logview.Entry }[]
    local function items_of(entries)
      local out = {}
      for i, e in ipairs(entries) do
        out[i] = { pos = i, e = e }
      end
      return out
    end

    local MIN = 60000

    --- An entry at minute `m` of 2026-03-02 (UTC).
    local function at(m, fields)
      local e = {
        t_ms = time.civil_ms(2026, 3, 2, 8, 0, 0, 0) + m * MIN,
        kind = "",
        text = fields and fields.text or ("entry at " .. m),
        src = m + 1,
        src_end = m + 1,
      }
      for k, v in pairs(fields or {}) do
        e[k] = v
      end
      return e
    end

    describe("logview.core.timeline: the model", function()
      it("picks a round column length that fits the columns asked for", function()
        assert.equals(10 * MIN, timeline.step_for(230 * MIN, 40))
        assert.equals(30000, timeline.step_for(30 * MIN, 60), "60 columns of 30 s fit exactly")
        assert.equals(MIN, timeline.step_for(31 * MIN, 60))
        assert.equals(1000, timeline.step_for(30 * 1000, 60))
        -- Beyond the last step (a year): whole years, as many as the columns need.
        local year = 365 * 24 * 60 * MIN
        assert.equals(year, timeline.step_for(5 * year, 10))
        local step = timeline.step_for(1e15, 10)
        assert.equals(0, step % year)
        assert.is_true(math.ceil(1e15 / step) <= 10)
      end)

      it("never builds more columns than MAX_BUCKETS, over any span", function()
        -- .NET's DateTime.MinValue beside a time of today.
        local min_value = { t_ms = time.civil_ms(1, 1, 1, 0, 0, 0, 0), kind = "", text = "min" }
        local m = timeline.build(items_of({ min_value, at(0) }), { mode = "utc", columns = 60 })
        assert.is_true(#m.buckets <= 60, #m.buckets .. " columns")
        m = timeline.build(
          items_of({ min_value, at(0) }),
          { mode = "utc", columns = timeline.MAX_BUCKETS }
        )
        assert.is_true(#m.buckets <= timeline.MAX_BUCKETS, #m.buckets .. " columns")
        -- A range far wider than the entries: still bounded.
        local r = { from = at(0).t_ms, to = at(0).t_ms + 3650 * 24 * 60 * MIN, mode = "utc" }
        m = timeline.build(items_of({ at(0) }), { mode = "utc", range = r, columns = 60 })
        assert.is_true(#m.buckets <= 60, #m.buckets .. " columns")
      end)

      it("counts entries, errors and warnings per column on the mode's clock", function()
        local d = doc_of(TWODAY)
        local m = timeline.build(items_of(d.entries), { mode = "original", columns = 40 })
        assert.equals(10 * MIN, m.step)
        assert.equals(23, #m.buckets)
        assert.equals("2026-03-02 22:30:00.000", time.format(m.from, "datetime"))
        assert.equals(8, m.total)
        assert.equals(1, m.errors)
        assert.equals(1, m.warns)
        assert.equals(0, m.untimed)
        -- 00:40 local: column 14 holds the error
        assert.equals(1, m.buckets[14].errors)
        local u = timeline.build(items_of(d.entries), { mode = "utc", columns = 40 })
        assert.equals("2026-03-02 20:30:00.000", time.format(u.from, "datetime"))
      end)

      it("a range bounds it, its open side takes the entries'", function()
        local d = doc_of(TWODAY)
        local from = time.civil_ms(2026, 3, 3, 0, 0)
        local r = { from = from, to = from + 60 * MIN, mode = "original", text = "" }
        local m =
          timeline.build(items_of(d.entries), { mode = "original", range = r, columns = 12 })
        assert.equals(from, m.from)
        assert.equals(from + 60 * MIN, m.to)
        assert.equals(5 * MIN, m.step)
        assert.equals(3, m.total, "only the entries inside are counted")
      end)

      it(
        "lists errors once per column, known messages once, gaps, sessions and slow requests",
        function()
          local entries = {
            at(0, { level = "error", text = "first", corr = { sessionId = "abc123" } }),
            at(0, { level = "error", text = "second in the same column" }),
            at(2, { text = "click", corr = { sessionId = "abc123" }, dur_ms = 7000 }),
            at(30, { text = "late", corr = { sessionId = "abc123" } }),
            at(31, { text = "no time" }),
          }
          entries[5].t_ms = nil
          local m = timeline.build(items_of(entries), {
            mode = "utc",
            columns = 60,
            gap_ms = 10 * MIN,
            slow_ms = 5000,
            known = { [3] = { 1 } },
            known_title = function()
              return "Click intercepted"
            end,
          })
          local kinds = {}
          for _, ev in ipairs(m.events) do
            kinds[#kinds + 1] = ev.kind
          end
          assert.same({ "error", "session_start", "known", "slow", "gap", "session_end" }, kinds)
          assert.equals(2, m.events[1].count)
          assert.equals(1, m.events[1].src)
          assert.equals(30 * MIN, m.events[2].t_end - m.events[2].t)
          assert.equals("Click intercepted", m.events[3].text)
          assert.equals(7000, m.events[4].t_end - m.events[4].t)
          assert.equals("28 min", m.events[5].text)
          assert.equals(1, m.untimed)
        end
      )

      it("keeps at most MAX_EVENTS events and says how many went", function()
        local entries = {}
        for k = 1, timeline.MAX_EVENTS + 30 do
          entries[k] = at(k, { level = "error" })
        end
        local m = timeline.build(items_of(entries), { mode = "utc", columns = 400 })
        assert.equals(timeline.MAX_EVENTS, #m.events)
        assert.equals(30, m.events_dropped)
      end)

      it("over the cap gaps go first, the shortest first; a late error stays", function()
        -- gaps of 30, 59 and 110 minutes, then an error; room for three events
        local saved = timeline.MAX_EVENTS
        timeline.MAX_EVENTS = 3
        local entries =
          { at(0), at(30), at(31), at(90), at(200, { level = "error", text = "the late error" }) }
        local ok, m =
          pcall(timeline.build, items_of(entries), { mode = "utc", columns = 60, gap_ms = MIN })
        timeline.MAX_EVENTS = saved
        assert.is_true(ok, m)
        assert.equals(3, #m.events)
        assert.equals(1, m.events_dropped)
        assert.same({ "59 min", "1 h 50 min", "the late error" }, {
          m.events[1].text,
          m.events[2].text,
          m.events[3].text,
        })
      end)

      it("lists no gap shorter than two columns", function()
        local m = timeline.build(items_of({ at(0), at(30), at(240) }), {
          mode = "utc",
          columns = 10,
          gap_ms = MIN,
        })
        assert.equals(30 * MIN, m.step)
        assert.equals(1, #m.events, "30 min is one column: only the 210-minute gap")
        assert.equals("3 h 30 min", m.events[1].text)
      end)

      it("a merged view counts each log per column", function()
        local merged =
          require("lib.lua.logview.merge").build({ doc_of(GATEWAY), doc_of(FILESERVICE) })
        local tag = function(e)
          return merged.files[e.file].tag
        end
        local m =
          timeline.build(items_of(merged.entries), { mode = "utc", columns = 30, tag_of = tag })
        assert.same({ "merge-gateway", "merge-fileservice" }, m.tags)
        local first = m.buckets[1].by_tag
        assert.is_true(first["merge-gateway"] > 0 and first["merge-fileservice"] > 0)
      end)

      it("nothing to show without a time; the columns are capped", function()
        local m, err = timeline.build(
          { { pos = 1, e = { kind = "", text = "x", src = 1, src_end = 1 } } },
          {
            mode = "utc",
          }
        )
        assert.is_nil(m)
        assert.matches("no entry with a time", err)
        local d = doc_of(TWODAY)
        local big = timeline.build(items_of(d.entries), { mode = "utc", columns = 1e9 })
        assert.is_true(#big.buckets <= timeline.MAX_BUCKETS)
      end)
    end)

    describe("logview.core.timeline: renderings", function()
      local d = doc_of(TWODAY)
      local model =
        timeline.build(items_of(d.entries), { mode = "original", columns = 40, gap_ms = 5 * MIN })

      it("text: head, date row across midnight, axis, bars, events with their rows", function()
        local t = timeline.text(model, { title = "twoday-import.log" })
        assert.matches(
          "2026-03-02 22:30 – 2026-03-03 02:20 (original) · 10 min/column · 8 entries · 1 error · 1 warning",
          t.lines[1],
          1,
          true
        )
        assert.equals("date      03-02    03-03         ", t.lines[3])
        assert.equals("time      22:30 23:30 00:30 01:30 ", t.lines[4])
        assert.equals(
          "entries   █···█···██···███······█",
          t.lines[5]
        )
        assert.is_true(t.bar_rows[5] and t.bar_rows[6] and t.bar_rows[7])
        local error_row
        for row, ev in pairs(t.events) do
          if ev.kind == "error" then
            error_row = row
          end
        end
        assert.matches(
          "00:40:00  error     Import batch 3 failed: timeout",
          t.lines[error_row],
          1,
          true
        )
      end)

      it("markdown: one row per column, empty runs as one row, links in the live view", function()
        local md = table.concat(timeline.markdown(model, { links = true }), "\n")
        assert.matches("| Spalte | 10 min |", md, 1, true)
        assert.matches("| _22:40 – 23:10_ | 0 | | | |", md, 1, true)
        assert.matches(
          "| Zeitraum | 2026-03-02 22:30 – 2026-03-03 02:20 (wie geschrieben) |",
          md,
          1,
          true
        )
        assert.matches(
          ("| [00:40](range/%d/%d) | 1 | 1 |  |"):format(
            model.buckets[14].from,
            model.buckets[14].from + model.step
          ),
          md,
          1,
          true
        )
        assert.matches(
          "- `00:40:00` **Fehler** Import batch 3 failed: timeout [Z. 5](entry/5)",
          md,
          1,
          true
        )
        assert.matches("**Lücke** 40 min ohne Eintrag", md, 1, true)
        local plain = table.concat(timeline.markdown(model), "\n")
        assert.is_nil(plain:find("](range/", 1, true))
        assert.matches("(Z. 5)", plain, 1, true)
      end)

      it("mermaid: a gantt block, names without colons, errors as milestones", function()
        local mm = timeline.mermaid(model, { title = "twoday: import" })
        assert.equals("```mermaid", mm[1])
        assert.equals("gantt", mm[2])
        assert.equals("  title twoday import (wie geschrieben)", mm[3])
        assert.equals("```", mm[#mm])
        local text = table.concat(mm, "\n")
        assert.matches(
          "    Import batch 3 failed timeout :crit, milestone, 2026-03-03 00:40:00.000, 0d",
          text,
          1,
          true
        )
        assert.matches(
          "    3 Einträge :2026-03-03 00:40:00.000, 2026-03-03 01:10:00.000",
          text,
          1,
          true
        )
        assert.matches(
          "    40 min ohne Eintrag :done, 2026-03-02 22:30:00.000, 2026-03-02 23:10:00.000",
          text,
          1,
          true
        )
      end)

      it("the export carries it after the head, as a table or as Mermaid", function()
        local export = require("lib.lua.logview.export")
        local doc = export.document(d, { timeline = model })
        local text = table.concat(doc, "\n")
        assert.matches("| Fehler / Warnungen | 1 / 1 |\n\n## Zeitstrahl\n", text, 1, true)
        local mm =
          table.concat(export.document(d, { timeline = model, timeline_variant = "mermaid" }), "\n")
        assert.matches("## Zeitstrahl\n\n```mermaid\ngantt", mm, 1, true)
      end)
    end)
  end
end
