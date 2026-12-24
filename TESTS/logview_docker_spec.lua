-- TESTS/logview_docker_spec.lua -- the container log format of lib.lua.logview: compose prefix, colours,
-- continuation lines, detection beside the other formats.
---@diagnostic disable: need-check-nil

return function(H)
  local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local describe, it, assert = dofile(here .. "/support/busted_lite.lua")(H)

  local doc = require("lib.lua.logview.doc")
  local docker = require("lib.lua.logview.formats.docker")

  local ESC = string.char(27)

  describe("logview docker format", function()
    it("takes the colours and the compose prefix off", function()
      assert.equals(
        "red x",
        docker.strip_ansi(ESC .. "[31;1mred" .. ESC .. "[0m " .. ESC .. "[2Kx")
      )
      local service, rest = docker.compose_prefix("web-1  | hello | there")
      assert.equals("web-1", service)
      assert.equals("hello | there", rest)
      local none, same = docker.compose_prefix("a line without one")
      assert.is_nil(none)
      assert.equals("a line without one", same)
    end)

    it("reads a coloured compose log with a stack trace", function()
      local text = table.concat({
        ESC .. "[36mweb-1  | " .. ESC .. "[0m2026-05-06T19:27:53.748123456Z listening on :8080",
        ESC .. "[36mweb-1  | " .. ESC .. "[0m2026-05-06T19:27:54.000000000Z ERROR: refused",
        ESC
          .. "[36mweb-1  | "
          .. ESC
          .. "[0m2026-05-06T19:27:54.000000001Z     at connect (db.js:12)",
        "db-1   | 2026-05-06T19:27:55.000000000Z level=warn msg=slow",
      }, "\n")
      local d = doc.build(text, "compose.log")
      assert.equals("docker", d.format.id)
      assert.equals(3, #d.entries)
      assert.equals("web-1", d.entries[1].source)
      assert.equals("listening on :8080", d.entries[1].text)
      assert.is_nil(d.entries[1].level)
      assert.equals("error", d.entries[2].level)
      assert.equals("19:27:54.000", d.entries[2].time)
      assert.truthy(vim.inspect(d.entries[2].body):find("    at connect (db.js:12)", 1, true))
      assert.equals("warn", d.entries[3].level)
      assert.equals("db-1", d.entries[3].source)
    end)

    it("leaves a Consul log to hclog", function()
      local d = doc.build("2024-05-06T19:27:53.748Z [WARN]  agent: x\n", "a.log")
      assert.equals("hclog", d.format.id)
    end)

    --- A stamped line, with a compose service in front when `service` is given.
    ---@param service string|nil
    ---@param n integer  the second
    ---@param message string
    local function line(service, n, message)
      local stamped = ("2026-05-06T19:27:%02d.000000000Z %s"):format(n, message)
      return service and ("%-6s | %s"):format(service, stamped) or stamped
    end

    local function build(lines)
      return doc.build(table.concat(lines, "\n") .. "\n", "compose.log")
    end

    it("gives a continuation line to the last entry of its own service", function()
      local d = build({
        line("web-1", 1, "ERROR: refused"),
        line("db-1", 2, "ready"),
        line("web-1", 3, "    at connect (db.js:12)"),
        line("db-1", 4, "    detail of db"),
        line("web-1", 5, "    at run (app.js:3)"),
        line("web-1", 6, "next"),
      })
      assert.equals(3, #d.entries)
      local web, db, after = d.entries[1], d.entries[2], d.entries[3]
      assert.same({ 1, 5 }, { web.src, web.src_end })
      assert.same({ 2, 4 }, { db.src, db.src_end })
      assert.same({ 6, 6 }, { after.src, after.src_end })
      assert.equals("stack", web.body[1].kind)
      assert.same(
        { "ERROR: refused", "    at connect (db.js:12)", "    at run (app.js:3)" },
        web.body[1].value.lines
      )
      assert.same({ 1, 3, 5 }, web.body[1].value.srcs)
      assert.equals("lines", db.body[1].kind)
      assert.equals(4, db.body[1].src)
      assert.same({ 4 }, db.body[1].srcs)
    end)

    it("leaves the line numbers of a trace in one run as they were", function()
      local d = build({ line(nil, 1, "ERROR: x"), line(nil, 2, "    at a (b.js:1)") })
      assert.is_nil(d.entries[1].body[1].value.srcs)
    end)

    it("starts an entry for a service whose first line is a continuation", function()
      local d = build({
        line("web-1", 1, "ready"),
        line("db-1", 2, "    at tail (db.js:1)"),
        line("db-1", 3, "    at tail (db.js:2)"),
      })
      assert.equals(2, #d.entries)
      assert.equals("db-1", d.entries[2].source)
      assert.equals(3, d.entries[2].src_end)
    end)

    it("keeps a trace whole across a stamped blank line", function()
      for _, blank in ipairs({ "", "   " }) do
        local d = build({
          line(nil, 1, "ERROR: x"),
          line(nil, 2, "    at a (b.js:1)"),
          line(nil, 3, blank),
          line(nil, 4, "    at c (d.js:2)"),
        })
        assert.equals(1, #d.entries)
        assert.equals(4, d.entries[1].src_end)
      end
    end)

    it("takes the first bracket or word that names a level", function()
      local cases = {
        ["[main] level=error msg=x"] = "error",
        ["[main] ERROR x"] = "error",
        ["[main] [WARN] x"] = "warn",
        ["[pool-1-thread-2] ERROR: x"] = "error",
        ["[WARN] ERROR x"] = "warn",
        ["[main] GET /health"] = "none",
      }
      for message, level in pairs(cases) do
        local d = build({ line(nil, 1, message) })
        assert.equals(level, d.entries[1].level or "none")
      end
    end)

    it("takes OSC 8 links and the other escape sequences off", function()
      local link = ESC
        .. "]8;;https://example.org"
        .. ESC
        .. "\\docs"
        .. ESC
        .. "]8;;"
        .. ESC
        .. "\\"
      assert.equals("docs", docker.strip_ansi(link))
      assert.equals("ab", docker.strip_ansi(ESC .. "(Ba" .. ESC .. "=b" .. ESC .. ">"))
      assert.equals("x", docker.strip_ansi(ESC .. "]0;title\7x"))
    end)

    it("reads [ERROR] after Docker's time as a container log, not as hclog", function()
      local d = build({ line(nil, 1, "[ERROR] boom"), line(nil, 2, "[INFO] ok") })
      assert.equals("docker", d.format.id)
      assert.equals("error", d.entries[1].level)
      assert.equals("[ERROR] boom", d.entries[1].text)
    end)

    it("keeps the file's line numbers across a progress bar's CR", function()
      local d = build({
        line("web-1", 1, "pull 10%\rpull 100%"),
        line("web-1", 2, "ERROR: after") .. "\r",
      })
      assert.equals(2, d.lines)
      assert.equals("pull 100%", d.entries[1].text)
      assert.equals(2, d.entries[2].src)
      assert.equals("ERROR: after", d.entries[2].text)
    end)

    it("reads the bracketed prefix of podman-compose", function()
      local d = build({
        ESC .. "[1;32m[web]   |" .. ESC .. "[0m " .. line(nil, 1, "ERROR: x"),
        "[db]    | " .. line(nil, 2, "ready"),
        "[web]   | " .. line(nil, 3, "    at a (b.js:1)"),
      })
      assert.equals("docker", d.format.id)
      assert.equals(2, #d.entries)
      assert.equals("web", d.entries[1].source)
      assert.equals(3, d.entries[1].src_end)
      assert.equals("db", d.entries[2].source)
    end)

    it("ends a folded run at the last line any of its entries holds", function()
      local d = build({
        line("web-1", 1, "retry"),
        line("web-1", 2, "retry"),
        line("web-1", 3, "other"),
      })
      d.entries[1].src_end = 9
      local folded = require("lib.lua.logview.collapse").run(d.entries)
      assert.equals(9, folded[1].src_end)
    end)
  end)
end
