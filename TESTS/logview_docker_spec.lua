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
  end)
end
