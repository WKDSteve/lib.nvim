-- TESTS/model_rule_spec.lua -- lib.lua.model_rule (a text about models read as a rule) and lib.nvim.model_rule (the
-- file it lives in).
--
-- The cases of the reader are in fixtures/model_rule_cases.json: ai-desktop reads the same text in C++ and is held to
-- the same file. A case names only what is there; what it leaves out has to be empty.

return function(H)
  local eq, ok = H.eq, H.ok

  local core = require("lib.lua.model_rule")
  local file = require("lib.nvim.model_rule")
  local fs_json = require("lib.nvim.fs.json")

  local here = debug.getinfo(1, "S").source:sub(2):gsub("\\", "/"):match("^(.*)/[^/]*$")
  local cases = assert(fs_json.read(here .. "/fixtures/model_rule_cases.json"))
  eq(cases.schema, 1, "the cases have the schema this spec reads")
  ok(
    #cases.parse > 60 and #cases.family > 20 and #cases.decide > 12 and #cases.choose > 20,
    "no list of cases is cut"
  )

  -- ------------------------------------------------------------------ the text

  for _, case in ipairs(cases.parse) do
    local rule = core.parse(case.text)
    local name = "parse " .. vim.inspect(case.text) .. ": "
    for _, key in ipairs({ "off", "prefer", "ask", "conflicts", "versions" }) do
      eq(table.concat(rule[key], " "), table.concat(case[key] or {}, " "), name .. key)
    end
    eq(
      rule.only and table.concat(rule.only, " "),
      case.only and table.concat(case.only, " "),
      name .. "only"
    )
    eq(vim.inspect(rule.unread), vim.inspect(case.unread or {}), name .. "unread")
    eq(rule.text, case.text, name .. "keeps the text")
    local says = case.off or case.prefer or case.ask or case.only or case.unread
    eq(core.is_active(rule), says ~= nil, name .. "is_active")
    eq(
      core.describe(rule) ~= "",
      says ~= nil,
      name .. "describe speaks when there is something to say"
    )
  end

  eq(core.is_active(core.parse(nil)), false, "parse: no text is no rule")
  eq(core.is_active(nil), false, "is_active: no rule")
  eq(
    core.describe(core.parse("bevorzugt Opus, kein Fable, bis Montag")),
    'off: fable; prefer: opus; not understood: "bis Montag"',
    "describe: one line with everything"
  )

  -- ---------------------------------------------------------------- the models

  for _, case in ipairs(cases.family) do
    eq(core.family(case.id, case["local"]), case.family, "family " .. case.id)
  end
  eq(core.family(nil), nil, "family: no id")

  for _, case in ipairs(cases.decide) do
    local verdict, why = core.decide(core.parse(case.text), case.family)
    local name = ("decide %q %s"):format(case.text, tostring(case.family))
    eq(verdict, case.result, name)
    eq(why, case.why, name .. ": why")
  end
  eq(core.decide(nil, "fable"), "ok", "decide: no rule")

  for _, case in ipairs(cases.choose) do
    local model, source = core.choose(core.parse(case.text), {
      recommended = case.recommended,
      default = case.default,
      default_local = case.default_local,
      default_named = case.default_named,
      can = case.can,
    })
    local name = ("choose %q %s/%s"):format(
      case.text,
      tostring(case.recommended),
      tostring(case.default)
    )
    eq(model, case.model, name)
    eq(source, case.source, name .. ": source")
  end

  -- a rule that cannot be read asks about the cloud and leaves the local model alone
  do
    local rule = core.unreadable()
    eq(core.decide(rule, "opus"), "ask", "unreadable: a model in the cloud is asked about")
    eq(core.decide(rule, nil), "ask", "unreadable: an unknown one as well")
    eq(core.decide(rule, "local"), "ok", "unreadable: a local one runs")
    eq(
      (core.choose(rule, { default = "claude-opus-5-6" })),
      nil,
      "unreadable: no model in the cloud is chosen"
    )
    eq(
      (core.choose(rule, { default = "x", default_local = true })),
      "x",
      "unreadable: a local default stays"
    )
  end

  -- ------------------------------------------------------------------ the file

  local dir = vim.fs.normalize(vim.fn.tempname()) .. "-model-rule"
  local path = dir .. "/deep/model-rule.json"

  ---@param text string
  local function put(text)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
  end

  local before = vim.env.AI_MODEL_RULE_FILE
  local passed, err = pcall(function()
    vim.env.AI_MODEL_RULE_FILE = nil
    local default = file.path()
    local tail = "/.local/share/ai-family/model-rule.json"
    ok(default ~= nil and default:sub(-#tail) == tail, "path: below the home folder")
    ok(not default:find("AppData", 1, true), "path: never below AppData")
    vim.env.AI_MODEL_RULE_FILE = path
    eq(file.path(), path, "path: the variable wins")

    local state = file.read()
    eq(state.state, "none", "read: no file is no rule")
    eq(state.etag, "", "read: no file has no tag")
    eq(core.is_active(state.rule), false, "read: no file limits nothing")

    eq(
      file.write("  bevorzugt Opus, kein Fable \n", { by = "spec", expect = "" }),
      true,
      "write: a new rule"
    )
    state = file.read()
    eq(state.state, "ok", "read: the rule is there")
    eq(state.text, "bevorzugt Opus, kein Fable", "read: the text, trimmed")
    eq(state.rule.off[1], "fable", "read: read as a rule")
    eq(state.set_by, "spec", "read: who set it")
    ok(
      state.set_at:find("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$") ~= nil,
      "read: when it was set, in UTC"
    )

    local wrote, why, reason = file.write("nur Sonnet", { expect = "" })
    eq(wrote, false, "write: a rule changed meanwhile is not overwritten")
    eq(reason, "changed", "write: and says so")
    ok(why ~= nil, "write: with a message")
    eq(file.read().text, "bevorzugt Opus, kein Fable", "write: the old rule is still there")
    eq(
      file.write("nur Sonnet", { expect = state.etag }),
      true,
      "write: with the tag it goes through"
    )
    eq(file.read().text, "nur Sonnet", "write: the new rule")

    eq(file.write(" \n"), true, "write: an empty text takes the rule away")
    eq(vim.uv.fs_stat(path), nil, "write: and the file")
    eq(file.write(""), true, "write: twice is fine")

    for label, text in pairs({
      ["too long"] = ("x"):rep(file.MAX_TEXT + 1),
      ["a control character"] = "kein Fable\27[31m",
      ["no UTF-8"] = "kein Fable \255",
    }) do
      local _, _, refusal = file.write(text)
      eq(refusal, "refused", "write: refuses " .. label)
    end
    eq((select(3, file.write(nil))), "refused", "write: refuses what is no text")
    eq(vim.uv.fs_stat(path), nil, "write: a refused text leaves nothing behind")
    eq(file.write("möglichst Opus"), true, "write: umlauts are fine")
    eq(file.read().rule.prefer[1], "opus", "read: and read back")

    -- there, but not readable: never the same as "no rule"
    for label, text in pairs({
      ["no JSON"] = "{",
      ["an empty file"] = "",
      ["a list"] = "[]",
      ["another schema"] = '{"schema":2,"text":"kein Fable"}',
      ["no text"] = '{"schema":1}',
      ["a text that is a number"] = '{"schema":1,"text":5}',
      ["a control character"] = '{"schema":1,"text":"kein\\u0007 Fable"}',
    }) do
      put(text)
      local bad = file.read()
      eq(bad.state, "unreadable", "read: unreadable, " .. label)
      ok(bad.err ~= nil and bad.err ~= "", "read: says why, " .. label)
      eq(core.decide(bad.rule, "opus"), "ask", "read: the cloud is asked about, " .. label)
      for _, new in ipairs({ "kein Opus", "" }) do
        local done, message, refusal = file.write(new)
        eq(done, false, "write: is not replaced blindly, " .. label)
        eq(refusal, "refused", "write: refused, " .. label)
        ok(message:find(bad.err, 1, true) ~= nil, "write: says why, " .. label)
      end
      eq(file.read().etag, bad.etag, "write: the file is as it was, " .. label)
    end
    eq(
      file.write("kein Fable", { expect = file.read().etag }),
      true,
      "write: an unreadable rule can be replaced"
    )
    eq(file.read().state, "ok", "read: and is one again")

    put('\239\187\191{"schema":1,"text":"kein Fable","set_at":7}')
    state = file.read()
    eq(state.state, "ok", "read: a BOM is no harm")
    eq(state.set_at, nil, "read: a date that is none is left out")
    put('{"schema":1,"text":"  "}')
    eq(file.read().state, "none", "read: a blank text is no rule")

    local real_stat = vim.uv.fs_stat
    vim.uv.fs_stat = function()
      return nil, "EACCES: permission denied", "EACCES"
    end
    local called, denied = pcall(file.read)
    vim.uv.fs_stat = real_stat
    ok(
      called and denied.state == "unreadable",
      "read: a file that may not be looked at is not no file"
    )

    vim.fn.delete(path)
    vim.fn.mkdir(path, "p")
    eq(file.read().state, "unreadable", "read: a folder in its place")
    eq((select(3, file.write("kein Fable", { expect = "" }))), "refused", "write: not over it")
  end)
  vim.env.AI_MODEL_RULE_FILE = before
  vim.fn.delete(dir, "rf")
  if not passed then
    error(err, 0)
  end
end
