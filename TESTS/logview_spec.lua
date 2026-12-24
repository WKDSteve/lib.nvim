-- TESTS/logview_spec.lua — lib.lua.logview: the pure core of the log reading copy (moved from
-- casedesk.nvim's logview/core): lines and entries, detection, the format register with
-- `register`/`unregister` and config specs, the JSON seam, a doc built from every general
-- format's fixture, and the rule that the core touches no `vim`, `os` or `io`.
--
-- The fixtures under TESTS/fixtures/logview/ are invented logs in the shape of the formats
-- (taken over from casedesk.nvim's TESTS/fixtures/logview/).
---@diagnostic disable: need-check-nil, missing-fields, param-type-mismatch, assign-type-mismatch

return function(H)
  local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local describe, it, assert = dofile(here .. "/support/busted_lite.lua")(H)

  local detect = require("lib.lua.logview.detect")
  local doc = require("lib.lua.logview.doc")
  local entries = require("lib.lua.logview.entries")
  local json = require("lib.lua.logview.json")
  local registry = require("lib.lua.logview.registry")

  local FIXTURES = here .. "/fixtures/logview/"

  ---@param name string
  ---@return string
  local function read(name)
    local f = assert(io.open(FIXTURES .. name, "rb"))
    local s = f:read("*a")
    f:close()
    return s
  end

  ---@param name string
  ---@return Lib.Logview.Doc
  local function doc_of(name)
    return doc.build(read(name), FIXTURES .. name)
  end

  ---@param list Lib.Logview.Format[]
  ---@return string[]
  local function ids(list)
    local out = {}
    for i, f in ipairs(list) do
      out[i] = f.id
    end
    return out
  end

  --- A minimal format: lines starting with `id:` are its entries.
  ---@param id string
  ---@param score? number
  ---@return Lib.Logview.Format
  local function fake(id, score)
    return {
      id = id,
      label = id,
      detect = function(head)
        return head[1] and head[1]:find("^" .. id .. ":") and (score or 0.9) or 0
      end,
      is_start = function(line)
        return line:find("^" .. id .. ":") ~= nil
      end,
      parse = function(raw)
        return { src = raw.src, src_end = raw.src_end, kind = id, text = raw.head }
      end,
    }
  end

  describe("lib.lua.logview.entries", function()
    it("splits CRLF and LF; the last newline is no line of its own", function()
      assert.same({ "a", "b", "c", "", "d" }, entries.lines("a\r\nb\r\r\nc\n\nd\n"))
      -- a lone CR (a progress bar) stays in its line: the numbers are the file's
      assert.same({ "10%\r100%", "b" }, entries.lines("10%\r100%\nb\r"))
      -- a text without any LF is split at CR
      assert.same({ "a", "b" }, entries.lines("a\rb\r"))
      assert.same({}, entries.lines(""))
    end)

    it("cuts at starts, keeps continuation lines and the original line numbers", function()
      local raw = entries.cut({ "head", "S one", "  more", "S two", "" }, function(l)
        return l:sub(1, 1) == "S"
      end)
      assert.equals(3, #raw)
      assert.same({ src = 1, src_end = 1, head = "head", cont = {}, orphan = true }, raw[1])
      assert.same({ src = 2, src_end = 3, head = "S one", cont = { "  more" } }, raw[2])
      assert.same({ src = 4, src_end = 5, head = "S two", cont = { "" } }, raw[3])
    end)
  end)

  describe("lib.lua.logview.detect", function()
    it("scores the head, highest first; a raising or NaN detect scores 0", function()
      local boom = fake("boom")
      boom.detect = function()
        error("broken format")
      end
      local nan = fake("nan")
      nan.detect = function()
        return 0 / 0
      end
      local a, b = fake("a", 0.6), fake("a", 0.9)
      b.id = "b"
      local scores = detect.scores({ "a: x" }, "f.log", { boom, nan, a, b })
      assert.same({ "b", "a" }, { scores[1].format.id, scores[2].format.id })
      assert.equals(2, #scores)
    end)

    it("equal scores keep the order given; below THRESHOLD nothing claims the file", function()
      local first, second = fake("x"), fake("x")
      second.id = "y"
      assert.equals("x", detect.best({ "x: 1" }, "f", { first, second }).id)
      local low = fake("x", detect.THRESHOLD / 2)
      local none, best = detect.best({ "x: 1" }, "f", { low })
      assert.is_nil(none)
      assert.equals(detect.THRESHOLD / 2, best)
    end)
  end)

  describe("lib.lua.logview.registry", function()
    it("ships the general formats, most specific first; no product format", function()
      assert.same({
        "browserstack",
        "appium",
        "serilog_text",
        "serilog_json",
        "flexnet",
        "hclog",
        "log4net",
        "docker",
      }, ids(registry.builtin()))
    end)

    it("register: in front of `before`, else at the end; again replaces; unregister", function()
      local ok, err = pcall(function()
        registry.register(fake("mine"), { before = "serilog_text" })
        registry.register(fake("last"))
        assert.same({
          "browserstack",
          "appium",
          "mine",
          "serilog_text",
          "serilog_json",
          "flexnet",
          "hclog",
          "log4net",
          "docker",
          "last",
        }, ids(registry.builtin()))
        -- the same id again: replaced, at its new place
        registry.register(fake("mine"))
        assert.same("mine", ids(registry.builtin())[10])
        assert.equals(10, #registry.builtin())
        -- `before` an id that is not there: at the end
        registry.register(fake("other"), { before = "nope" })
        assert.equals("other", ids(registry.builtin())[11])
        -- the same id as a shipped format: replaces it in place
        local own = fake("hclog")
        registry.register(own)
        assert.equals(own, registry.builtin()[6])
        assert.is_true(registry.unregister("hclog"))
        assert.is_false(registry.unregister("hclog"))
        assert.equals("hclog", ids(registry.builtin())[6])
      end)
      for _, id in ipairs({ "mine", "last", "other", "hclog" }) do
        registry.unregister(id)
      end
      assert(ok, err)
      assert.equals(8, #registry.builtin())
    end)

    it("register takes a module name and refuses what is no format", function()
      local f = registry.register("lib.lua.logview.formats.hclog")
      assert.equals(require("lib.lua.logview.formats.hclog"), f)
      registry.unregister("hclog")
      for _, bad in ipairs({
        { 42, "not a table" },
        { { label = "no id" }, "needs an `id`" },
        { { id = "raw", detect = print, is_start = print, parse = print }, "needs an `id`" },
        { { id = "x", detect = print, is_start = print }, "parse: not a function" },
        { { id = "x", detect = print, is_start = print, parse = print, header = 1 }, "header" },
      }) do
        local ok, err = pcall(registry.register, bad[1])
        assert.is_false(ok)
        assert.matches(bad[2], err, 1, true)
      end
      local ok, err = pcall(registry.register, fake("x"), { before = 3 })
      assert.is_false(ok)
      assert.matches("`before` is not a format id", err, 1, true)
    end)

    it("a report needs `sections` instead of `parse`, and doc cuts it by them", function()
      local report = {
        id = "report",
        label = "a report",
        kind = "report",
        detect = function(head)
          return head[1] == "REPORT" and 1 or 0
        end,
        is_start = function()
          return false
        end,
        sections = function(lines)
          return { { src = 1, src_end = #lines, kind = "SEC", text = lines[2] } }
        end,
      }
      local ok, err = pcall(function()
        registry.register(report)
        local d = doc.build("REPORT\nfirst section\nmore", "r.txt")
        assert.equals("report", d.format.id)
        assert.is_true(d.report)
        assert.same({ { src = 1, src_end = 3, kind = "SEC", text = "first section" } }, d.entries)
        -- a broken `sections` leaves the file readable line by line
        report.sections = function()
          error("boom")
        end
        local raw = doc.build("REPORT\nfirst section", "r.txt")
        assert.equals("raw", raw.format.id)
        assert.equals(2, #raw.entries)
      end)
      registry.unregister("report")
      assert(ok, err)
    end)

    it("list: resolved again after register, and for another specs table", function()
      local before = registry.list()
      assert.equals(before, (registry.list()))
      registry.register(fake("zz"))
      local after = registry.list()
      registry.unregister("zz")
      assert.is_true(before ~= after)
      assert.equals("zz", after[#after].id)
      assert.is_true(after ~= registry.list())
      local specs = { { id = "own", start = "^own " } }
      assert.equals("own", registry.list(specs)[1].id)
    end)

    it("resolve: own formats first, overrides in place, disabled out, issues named", function()
      local formats, issues = registry.resolve({
        {
          id = "myapp",
          start = "^%d%d%d%d%-%d%d%-%d%d ",
          time = "^(%S+ %S+)",
          level = "%[(%u+)%]",
        },
        { id = "hclog", label = "Consul" },
        { id = "flexnet", enabled = false },
        "not a table",
        { label = "no id" },
        { id = "bad", start = "[" },
        { id = "fn", start = "^x", parse = "nope" },
        { id = "nostart" },
        { id = "myapp", start = "^y" },
      }, { where = "log_view.formats" })
      assert.same({
        "myapp",
        "browserstack",
        "appium",
        "serilog_text",
        "serilog_json",
        "hclog",
        "log4net",
        "docker",
      }, ids(formats))
      assert.equals("Consul", formats[6].label)
      assert.equals(require("lib.lua.logview.formats.hclog").parse, formats[6].parse)
      assert.is_false(formats[1].builtin)
      assert.same({
        "log_view.formats[4]: not a table",
        'log_view.formats[5]: needs an `id` (a string other than "raw")',
        "log_view.formats[6] (bad): start: not a Lua pattern",
        "log_view.formats[7] (fn): parse: not a function",
        "log_view.formats[8] (nostart): needs `start` (a Lua pattern) or `is_start` (a function)",
        "log_view.formats[9] (myapp): the id is already used by log_view.formats[1]",
      }, issues)
      local _, bad = registry.resolve("nope")
      assert.same({ "formats: not a list of formats" }, bad)
    end)

    it("a spec's default detect and parse: time onto UTC, level, the body", function()
      local f = registry.resolve({
        { id = "own", start = "^%d", time = "^(%S+)", level = "%[(%u+)%]" },
      })[1]
      assert.equals(registry.START_CONFIDENCE, f.detect({ "2026 a", "", "2026 b", "x" }))
      assert.equals(0, f.detect({ "x", "y", "2026" }))
      local e = f.parse({
        src = 3,
        src_end = 4,
        head = "2026-03-02T10:00:00.250+02:00 [WARN] hello",
        cont = { "detail" },
      }, { filename = "own.log" })
      assert.equals(require("lib.lua.time.parse").civil_ms(2026, 3, 2, 8, 0, 0, 250), e.t_ms)
      assert.equals(120, e.offset_min)
      assert.equals("10:00:00.250", e.time)
      assert.equals("warn", e.level)
      assert.equals("WAR", e.kind)
      assert.same(
        { { kind = "lines", label = "lines", src = 4, value = { "detail" }, srcs = { 4 } } },
        e.body
      )
    end)

    it("level_of reads the usual level words", function()
      assert.equals("warn", registry.level_of("[WRN]"))
      assert.equals("info", registry.level_of("Information"))
      assert.equals("fatal", registry.level_of("CRITICAL"))
      assert.is_nil(registry.level_of("LOUD"))
      assert.is_nil(registry.level_of(nil))
    end)

    it("detect answers raw with the best score when nothing claims the file", function()
      local f, known, score = registry.detect({ "just text" }, "x.txt")
      assert.equals(registry.raw, f)
      assert.is_false(known)
      assert.equals(0, score)
    end)
  end)

  describe("lib.lua.logview.json", function()
    it("encode: keys sorted, numbers as Neovim writes them, empty dict kept", function()
      assert.equals(
        '{"a":[1,2,null,{}],"b":0.3333333333333333,"c":"x/y","d":1.234567890123457e+17,"e":7}',
        json.encode({
          e = 7.0,
          d = 123456789012345678,
          c = "x/y",
          b = 1 / 3,
          a = { 1, 2, vim.NIL, vim.empty_dict() },
        })
      )
      assert.equals("[]", json.encode({}))
      assert.equals("{}", json.encode(vim.empty_dict()))
      assert.equals("null", json.encode(require("lib.lua.null").NULL))
      assert.is_false((pcall(json.encode, 0 / 0)))
      assert.is_false((pcall(json.encode, { [true] = 1 })))
    end)

    it("decode asks M.decoder, else the host's vim.json.decode", function()
      local ok, v = json.decode('{"a":[1,null]}')
      assert.is_true(ok)
      assert.equals(1, v.a[1])
      assert.is_true(json.is_null(v.a[2]))
      local bad_ok, err = json.decode("{")
      assert.is_false(bad_ok)
      assert.is_string(err)
      local seen
      json.decoder = function(text)
        seen = text
        return { own = true }
      end
      local own_ok, own = json.decode("[]")
      json.decoder = nil
      assert.is_true(own_ok)
      assert.same({ own = true }, own)
      assert.equals("[]", seen)
    end)

    it("null, is_null, is_list and lines", function()
      assert.equals(vim.NIL, json.null())
      assert.is_true(json.is_null(require("lib.lua.null").NULL))
      assert.is_false(json.is_null(nil))
      assert.is_false(json.is_null(false))
      assert.is_true(json.is_list({ 1, 2 }))
      assert.is_true(json.is_list({}))
      assert.is_false(json.is_list({ 1, nil, 3 }))
      assert.is_false(json.is_list({ a = 1 }))
      assert.same({ "a", "", "b" }, json.lines("a\n\nb"))
      assert.same({ "" }, json.lines(""))
    end)
  end)

  describe("lib.lua.logview.doc: the general formats", function()
    it("serilog text: levels, UTC time, the request ids as correlation", function()
      local d = doc_of("serilog-gateway.log")
      assert.equals("serilog_text", d.format.id)
      assert.is_true(d.known)
      assert.equals(8, #d.entries)
      local e = d.entries[1]
      assert.is_not_nil(e.t_ms)
      assert.is_not_nil(e.level)
    end)

    it("serilog JSON: the template filled with sorted JSON, the exception as a stack", function()
      local d = doc_of("serilog-events.clef")
      assert.equals("serilog_json", d.format.id)
      assert.equals(
        'Numbers {"exp":1e+300,"huge":1.234567890123457e+17,"int":7,"intf":7,"list":[1,2,null,{"k":"v"}],"third":0.3333333333333333}',
        d.entries[5].text
      )
    end)

    it("appium and browserstack: requests paired with their answers", function()
      local a = doc_of("appium-server.ndjson.log")
      assert.equals("appium", a.format.id)
      assert.equals(8, #a.entries)
      local b = doc_of("browserstack-device.log")
      assert.equals("browserstack", b.format.id)
      assert.equals(11, #b.entries)
    end)

    it("hclog, log4net and flexnet from their line shapes", function()
      local cases = {
        {
          "hclog",
          "consul-1.log",
          "2024-05-06T19:27:53.748Z [WARN]  agent: BootstrapExpect is set to 1\n"
            .. "2024-05-06T19:27:54.000+0200 [ERROR] agent.anti_entropy: failed to sync\n",
          "agent.anti_entropy",
        },
        {
          "log4net",
          "Service.log",
          "2026-09-28 06:44:27,639 [11] WARN  Demo.SyncService - Trying to reconnect...\n"
            .. "2026-09-28 06:44:29,707 [6] ERROR Demo.Program - Error in background task\n"
            .. "System.Exception: boom\n   at Demo.Program.Run()\n",
          "Program",
        },
        {
          "flexnet",
          "flexnetls.2026.1.log",
          "2026-10-07T03:25:07,117Z WARN  - [0A1Bdemo.user] Unable to handle request\n"
            .. "2026-10-07T04:02:43,271Z INFO  - Server started\n",
          nil,
        },
      }
      for _, c in ipairs(cases) do
        local d = doc.build(c[3], c[2])
        assert.equals(c[1], d.format.id, c[2])
        assert.equals(2, #d.entries, c[2])
        assert.is_not_nil(d.entries[2].t_ms, c[2])
        if c[4] then
          assert.equals(c[4], d.entries[2].source, c[2])
        end
      end
      local log4net = doc.build(cases[2][3], "Service.log")
      assert.equals("stack", log4net.entries[2].body[1].kind)
      assert.equals("error", log4net.entries[2].level)
    end)

    it("an unknown file is shown line by line", function()
      local d = doc_of("unknown-tool.txt")
      assert.equals("raw", d.format.id)
      assert.is_false(d.known)
      assert.is_nil(d.confidence)
      assert.equals(4, #d.entries)
    end)

    it("a parse that raises keeps the entry with a note; a raising finish keeps them", function()
      local f = fake("frag")
      f.parse = function(raw)
        if raw.head:find("bad") then
          error("cannot parse")
        end
        return { src = raw.src, src_end = raw.src_end, kind = "F", text = raw.head }
      end
      f.finish = function()
        error("finish broke")
      end
      local d = doc.build("frag: good\nfrag: bad\n", "f.log", { formats = { f } })
      assert.equals("frag", d.format.id)
      assert.equals("F", d.entries[1].kind)
      assert.matches("parse failed: .*cannot parse", d.entries[2].note)
      assert.equals("frag: bad", d.entries[2].text)
    end)
  end)

  describe("lib.lua.logview: purity", function()
    --- Lines of a module's code (comments dropped) that name vim, os or io.
    ---@param path string
    ---@return string[]
    local function impure(path)
      local out = {}
      for line in io.lines(path) do
        local code = line:gsub("%-%-.*$", "")
        if
          code:find("%f[%w_]vim%f[^%w_]")
          or code:find("%f[%w_.]os%.")
          or code:find("%f[%w_.]io%.")
        then
          out[#out + 1] = line
        end
      end
      return out
    end

    it("no module but the JSON seam names vim, os or io", function()
      -- positive control: the detector finds the seam's own `rawget(_G, "vim")`
      local root = vim.fn.fnamemodify(here .. "/../lua/lib/lua/logview", ":p")
      assert.is_true(#impure(root .. "json.lua") > 0)
      local files = vim.fn.globpath(root, "**/*.lua", false, true)
      assert.is_true(#files >= 25, #files .. " files")
      for _, path in ipairs(files) do
        local name = path:gsub("\\", "/")
        if not name:find("/json%.lua$") and not name:find("/@types/") then
          assert.same({}, impure(path), name)
        end
      end
    end)
  end)
end
