-- TESTS/composer_greedy_spec.lua — `greedy`, `strict`, completion of a greedy value, and the data-loss hint.
--
-- Composer binds one word to an argument, the others land in `ctx.rest`: `sets delete my set` hit the set "my".

return function(H)
  local eq, ok = H.eq, H.ok
  local composer = require("lib.nvim.bindings.usercmd.composer")
  local tree = require("lib.nvim.bindings.usercmd.composer.tree")
  local complete = require("lib.nvim.bindings.usercmd.composer.complete")

  local real_notify, said = vim.notify, {}
  vim.notify = function(msg)
    if tostring(msg):find("LibGreedy", 1, true) then
      said[#said + 1] = tostring(msg)
    end
  end

  local got
  local function run(ctx)
    got = ctx
  end

  local names =
    { "my set", "my other set", "a --force b", "--force", "back\\slash", " lead", "tail " }

  composer.register_type("LIB_GREEDY_NAME", {
    validate = function(raw)
      return true, raw, nil
    end,
    complete = function(lead)
      return require("lib.nvim.bindings.usercmd.prefix")(names, lead)
    end,
  })

  local handle = composer.verb("LibGreedy", {
    bang = true,
    range = true,
    routes = {
      {
        path = { "sets", "delete" },
        args = { { name = "name", type = "LIB_GREEDY_NAME", greedy = true } },
        flags = {
          { name = "force", short = "f", bool = true },
          { name = "why" },
        },
        run = run,
      },
      { path = { "add" }, args = { { name = "text", greedy = true } }, run = run },
      {
        path = { "list" },
        args = {
          { name = "action", enum = { "lock", "remove" } },
          { name = "filter", optional = true, greedy = true },
        },
        kv = { { key = "view" } },
        run = run,
      },
      { path = { "count" }, args = { { name = "n", type = "INT", greedy = true } }, run = run },
      { path = { "plain" }, args = { { name = "one", optional = true } }, run = run },
      { path = { "one" }, strict = true, args = { { name = "name" } }, run = run },
      { path = { "none" }, strict = true, run = run },
      {
        path = { "many" },
        strict = true,
        args = { { name = "more", variadic = true, optional = true } },
        run = run,
      },
      {
        path = { "wipe" },
        strict = true,
        args = { { name = "x", optional = true } },
        flags = { { name = "dry", bool = true } },
        run = run,
      },
    },
  })

  local function settle()
    local passed = false
    vim.schedule(function()
      vim.schedule(function()
        passed = true
      end)
    end)
    vim.wait(1000, function()
      return passed
    end, 1)
  end

  ---@param line string|table
  ---@return table|nil ctx, string said
  local function ex(line)
    got, said = nil, {}
    local good, err = pcall(vim.cmd, line)
    ok(good, "runs: " .. vim.inspect(line) .. " " .. tostring(err))
    settle()
    return got, table.concat(said, "\n")
  end

  local function value(line, arg)
    local ctx = ex(line)
    return ctx and ctx.args[arg or "name"]
  end

  -- ── greedy ───────────────────────────────────────────────────────────────
  eq(value("LibGreedy sets delete my set"), "my set", "greedy: the whole rest of the line")
  eq(#got.rest, 0, "greedy: nothing left over")
  eq(got.pos[1], "my set", "greedy: ctx.pos holds the whole text")
  eq(
    value("LibGreedy add connection \t  refused  ", "text"),
    "connection \t  refused",
    "greedy: blanks as typed"
  )
  eq(value("LibGreedy add two\\ words here", "text"), "two words here", "greedy: an escaped blank")
  eq(
    value("LibGreedy add a\\\\ b\\x", "text"),
    "a\\ b\\x",
    "greedy: escaped backslash, others stay"
  )
  eq(value("LibGreedy add \\ x\\ ", "text"), " x ", "greedy: escaped blanks at both ends are kept")
  eq(
    value('LibGreedy add say "a  b" | c', "text"),
    'say "a  b" | c',
    "greedy: quotes and bar are text"
  )
  eq(value("LibGreedy! add x y", "text"), "x y", "greedy: the ! is no part of the text")
  eq(got.bang, true, "greedy: ...and is in ctx.bang")
  eq(value("1,1LibGreedy add x y", "text"), "x y", "greedy: nor is a range")
  eq(value("LibGreedy sets delete --force my set"), "my set", "greedy: a flag before")
  eq(got.flags.force, true, "greedy: ...is recognised")
  eq(value("LibGreedy sets delete my set -f"), "my set", "greedy: a short flag after")
  eq(got.flags.force, true, "greedy: ...is recognised too")
  eq(
    value("LibGreedy sets delete my   --force  set"),
    "my  set",
    "greedy: a flag between is cut out"
  )
  eq(value("LibGreedy sets delete --why=old my set"), "my set", "greedy: a value flag")
  eq(
    value("LibGreedy sets delete --why old my set"),
    "my set",
    "greedy: ...with its value as next word"
  )
  eq(got.flags.why, "old", "greedy: the value is the flag's")
  eq(
    value("LibGreedy sets delete -- --force  my set"),
    "--force  my set",
    "greedy: -- ends the flags"
  )
  eq(got.flags.force, nil, "greedy: ...and no flag was set")
  eq(
    value("LibGreedy add --color a", "text"),
    "--color a",
    "greedy: a route without flags keeps it"
  )
  local ctx, msg = ex("LibGreedy sets delete --nope x")
  eq(ctx, nil, "greedy: an unknown flag still refuses")
  ok(msg:find("unknown flag", 1, true), "greedy: ...and says so")

  eq(
    value("LibGreedy list remove foo  bar", "filter"),
    "foo  bar",
    "greedy: after another argument"
  )
  eq(value("LibGreedy list remove view=x foo bar", "filter"), "foo bar", "greedy: kv is not text")
  eq(got.kv.view, "x", "greedy: ...it is bound")
  eq(value("LibGreedy list lock", "filter"), nil, "greedy: an optional one can be left out")
  ctx, msg = ex("LibGreedy add")
  eq(ctx, nil, "greedy: a required one cannot")
  ok(msg:find("missing required argument {text...}", 1, true), "greedy: usage shows it: " .. msg)
  ctx, msg = ex("LibGreedy count 1 2")
  eq(ctx, nil, "greedy: the whole text is validated")
  ok(msg:find("'1 2' is not an integer", 1, true), "greedy: ...and named")

  -- arguments handed over as a table hold their own blanks
  eq(
    value({ cmd = "LibGreedy", args = { "add", "a  b", "c" } }, "text"),
    "a  b c",
    "greedy: nvim_cmd"
  )

  -- a verb that reads its quotes itself
  composer.verb("LibGreedyQuoted", {
    quotes = true,
    routes = { { path = {}, args = { { name = "text", greedy = true } }, run = run } },
  })
  eq(value('LibGreedyQuoted "a  b"   c', "text"), "a  b   c", "greedy: quotes verb")

  local declared = pcall(tree.build, {
    { path = { "x" }, run = run, args = { { name = "a", greedy = true }, { name = "b" } } },
  })
  eq(declared, false, "greedy: only on the last argument")

  -- an old route is as it was
  ctx = ex("LibGreedy plain a b c")
  eq(ctx and ctx.args.one, "a", "not greedy: one word")
  eq(ctx and table.concat(ctx.rest, "|"), "b|c", "not greedy: the others in ctx.rest")

  -- ── strict ───────────────────────────────────────────────────────────────
  ctx, msg = ex("LibGreedy one my set here")
  eq(ctx, nil, "strict: run does not run")
  ok(
    msg:find("unexpected arguments: 'set', 'here'", 1, true),
    "strict: the words are named: " .. msg
  )
  eq(value("LibGreedy one my\\ set"), "my set", "strict: one escaped word is one")
  ctx, msg = ex("LibGreedy none all")
  eq(ctx, nil, "strict: a route without arguments takes no word")
  ok(msg:find("unexpected argument: 'all'", 1, true), "strict: ...and says which")
  ok(ex("LibGreedy none") ~= nil, "strict: ...and runs without")
  ok(ex("LibGreedy many a b c") ~= nil, "strict: a variadic argument takes them")
  eq(ex("LibGreedy wipe a --dry b"), nil, "strict: a surplus word beside a flag")
  ok(ex("LibGreedy wipe a --dry") ~= nil, "strict: flags are not surplus")

  local strict_verb = composer.verb("LibGreedyStrict", {
    strict = true,
    routes = {
      { path = { "save" }, run = run },
      { path = { "loose" }, strict = false, run = run },
    },
  })
  eq(ex("LibGreedyStrict save x"), nil, "strict: for the whole verb")
  ok(ex("LibGreedyStrict loose x") ~= nil, "strict: a route says no")
  local built = composer.verb("LibGreedyBuilt"):strict():route("go", { run = run }):build()
  eq(ex("LibGreedyBuilt go x"), nil, "strict: the fluent form")

  -- ── a leading argument with blanks: refused, with a call that reads back ──
  local calls = {}
  local function record(...)
    local names_ = { ... }
    return function(c)
      local parts = {}
      for _, name in ipairs(names_) do
        parts[#parts + 1] = c.args[name]
      end
      calls[#calls + 1] = table.concat(parts, "|") .. (c.flags.exec and "|exec" or "")
      got = c
    end
  end
  composer.register_type("LIB_GREEDY_KNOWN", {
    validate = function(raw)
      if raw == "my set" or raw == "alpha" then
        return true, raw, nil
      end
      return false, nil, ("no session '%s'"):format(raw)
    end,
  })
  composer.verb("LibGreedyShapes", {
    bang = true,
    strict = true,
    routes = {
      {
        path = { "bulk", "rename" },
        args = { { name = "old" }, { name = "new" } },
        run = record("old", "new"),
      },
      {
        path = { "rename" },
        args = { { name = "from", type = "LIB_GREEDY_KNOWN" }, { name = "to" } },
        run = record("from", "to"),
      },
      {
        path = { "send" },
        args = { { name = "name" } },
        flags = { { name = "exec", bool = true } },
        run = record("name"),
      },
    },
  })
  composer.verb("LibGreedyCp", {
    quotes = true,
    routes = {
      {
        path = { "container", "cp" },
        strict = true,
        args = { { name = "src" }, { name = "dest" } },
        run = record("src", "dest"),
      },
    },
  })

  ---The calls a refusal proposes, without the command's prefix.
  local function proposed(line)
    calls = {}
    local _, text = ex(line)
    eq(#calls, 0, "shapes: run does not run: " .. line)
    local out = {}
    for one in text:gmatch("has blanks: :([^\n]+)") do
      out[#out + 1] = one
    end
    return out, text
  end

  ---Every proposed call, run as it is, in order.
  local function ran(lines)
    local out = {}
    for _, one in ipairs(lines) do
      calls = {}
      ex(one)
      out[#out + 1] = table.concat(calls, ";")
    end
    return table.concat(out, " / ")
  end

  local p = proposed("LibGreedyShapes bulk rename my file neu")
  eq(
    table.concat(p, " / "),
    "LibGreedyShapes bulk rename my\\ file neu / LibGreedyShapes bulk rename my file\\ neu",
    "shapes: two arguments"
  )
  eq(ran(p), "my file|neu / my|file neu", "shapes: ...both read back")

  local text
  p, text = proposed("LibGreedyShapes rename my set neu")
  eq(
    table.concat(p, " / "),
    "LibGreedyShapes rename my\\ set neu",
    "shapes: only what passes the checks"
  )
  ok(text:find("unexpected argument: 'neu'", 1, true), "shapes: not \"no session 'my'\": " .. text)
  eq(ran(p), "my set|neu", "shapes: ...reads back")

  p = proposed("LibGreedyShapes! send my   server --exec")
  eq(
    table.concat(p, " / "),
    "LibGreedyShapes! send my\\ \\ \\ server --exec",
    "shapes: bang, flag, blanks"
  )
  eq(ran(p), "my   server|exec", "shapes: ...reads back")

  p = proposed("LibGreedyCp container cp mein ordner ziel")
  eq(
    table.concat(p, " / "),
    'LibGreedyCp container cp "mein ordner" ziel / LibGreedyCp container cp mein "ordner ziel"',
    "shapes: a quotes verb is shown quotes"
  )
  eq(ran(p), "mein ordner|ziel / mein|ordner ziel", "shapes: ...reads back")

  -- ── completion ───────────────────────────────────────────────────────────
  ---The candidates at the end of `line`, and the value each one gives when the line is run with it.
  ---@param line string
  ---@param lead string  # what Neovim would hand over as the word being typed
  local function values(line, lead)
    local out = {}
    for _, candidate in ipairs(vim.fn.getcompletion(line, "cmdline")) do
      local full = line:sub(1, #line - #lead) .. candidate
      out[#out + 1] = value(full) or ("<nothing: " .. full .. ">")
    end
    table.sort(out)
    return table.concat(out, ";")
  end

  local all = vim.deepcopy(names)
  table.sort(all)
  eq(
    values("LibGreedy sets delete ", ""),
    table.concat(all, ";"),
    "completion: every name is read back as it is"
  )
  eq(values("LibGreedy sets delete my", "my"), "my other set;my set", "completion: first word")
  eq(values("LibGreedy sets delete my ", ""), "my other set;my set", "completion: second word")
  eq(values("LibGreedy sets delete my o", "o"), "my other set", "completion: within a word")
  eq(values("LibGreedy sets delete my\\ o", "my\\ o"), "my other set", "completion: escaped lead")
  eq(values("LibGreedy sets delete --force my s", "s"), "my set", "completion: after a flag")
  eq(
    values("LibGreedy sets delete a ", ""),
    "",
    "completion: what would read as a flag is not offered"
  )
  eq(
    table.concat(vim.fn.getcompletion("LibGreedy sets delete my o", "cmdline"), ";"),
    "other\\ set",
    "completion: what is inserted"
  )
  eq(
    #vim.fn.getcompletion("LibGreedy sets delete --why ", "cmdline"),
    0,
    "completion: a flag's value"
  )

  -- the key of the cursor, not the end of the line
  local root = tree.build(handle:spec().routes)
  eq(
    complete.candidates(
      root,
      "o",
      "LibGreedy sets delete my o zzz",
      false,
      #"LibGreedy sets delete my o"
    )[1],
    "other\\ set",
    "completion: up to the cursor"
  )

  -- ── the help float ───────────────────────────────────────────────────────
  local entries = require("lib.nvim.bindings.usercmd.composer.help.entries")
  local function inserts(committed)
    local out = {}
    for _, item in ipairs(entries.compute(root, committed, "").items) do
      if item.kind == "value" then
        out[#out + 1] = item.insert
      end
    end
    return out
  end
  ok(
    vim.tbl_contains(inserts({ "sets", "delete" }), "my\\ set"),
    "help: a picked value stays one token"
  )
  eq(#inserts({ "sets", "delete", "my" }), 0, "help: a value once begun offers no other")

  -- ── the hint ─────────────────────────────────────────────────────────────
  local function hinted(verb)
    local out = {}
    for _, h in ipairs(composer.hints()) do
      if h.verb == verb then
        out[#out + 1] = table.concat(h.path, " ")
      end
    end
    return out
  end

  local plain = { { name = "a", optional = true } }
  composer.verb("LibGreedyHint", {
    routes = {
      { path = { "delete" }, args = plain, run = run },
      { path = { "set-remove" }, run = run },
      { path = { "write" }, bang = true, run = run },
      { path = { "tags" }, args = { { name = "what", enum = { "add", "rename" } } }, run = run },
      { path = { "save" }, strict = true, run = run },
      { path = { "rename" }, args = { { name = "to", greedy = true } }, run = run },
      { path = { "show" }, args = plain, run = run },
      { path = { "removed" }, run = run },
    },
  })
  composer.verb("LibGreedySave", { routes = { { path = {}, run = run } } })
  eq(
    table.concat(hinted("LibGreedyHint"), "|"),
    "delete|set-remove|tags|write",
    "hint: which routes"
  )
  eq(#hinted("LibGreedySave"), 1, "hint: a word in the verb's name")
  eq(#hinted("LibGreedy"), 0, "hint: greedy and strict are fine")
  eq(#hinted(strict_verb:name()), 0, "hint: a strict verb is fine")
  eq(#hinted(built:name()), 0, "hint: ...also the fluent one")
  for _, r in ipairs(composer.check_all().LibGreedyHint) do
    eq(r.ok, true, "hint: never red")
  end

  vim.notify = real_notify
  for _, name in ipairs({
    "LibGreedy",
    "LibGreedyQuoted",
    "LibGreedyStrict",
    "LibGreedyBuilt",
    "LibGreedyHint",
    "LibGreedySave",
    "LibGreedyShapes",
    "LibGreedyCp",
  }) do
    pcall(vim.api.nvim_del_user_command, name)
  end
end
