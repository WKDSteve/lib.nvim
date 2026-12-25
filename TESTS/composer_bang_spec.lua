-- TESTS/composer_bang_spec.lua — `:Verb!` and the routes that do not know it.
--
-- Neovim has one `!` per command, so it lets it through for every route as soon as one of them wants it.

return function(H)
  local eq = H.eq
  local composer = require("lib.nvim.bindings.usercmd.composer")

  local real_notify, ran, said = vim.notify, {}, {}
  vim.notify = function(msg, level)
    -- in a full run a spec before this one may still have something to say
    if tostring(msg):find("LibBangSpec", 1, true) then
      said[#said + 1] = { msg = msg, level = level }
    end
  end

  local function run(name)
    return function(ctx)
      ran[#ran + 1] = name .. (ctx.bang and "!" or "")
    end
  end

  ---@param bang boolean|nil
  local function verb(bang)
    composer.verb("LibBangSpec", {
      bang = bang,
      default = run("default"),
      routes = {
        {
          path = { "save" },
          bang = true,
          args = { { name = "to", optional = true } },
          run = run("save"),
        },
        { path = { "log" }, args = { { name = "n", type = "INT" } }, run = run("log") },
        { path = { "log", "clear" }, run = run("log clear") },
      },
    })
  end

  ---What ran, what was said.
  ---@param line string
  local function ex(line)
    ran, said = {}, {}
    local ok, err = pcall(vim.cmd, line)
    -- the messages of a dispatch come with the next tick
    local passed = false
    vim.schedule(function()
      vim.schedule(function()
        passed = true
      end)
    end)
    vim.wait(1000, function()
      return passed
    end, 1)
    local msgs = {}
    for i, one in ipairs(said) do
      msgs[i] = one.msg
    end
    return table.concat(ran, ","), table.concat(msgs, "\n"), ok, tostring(err)
  end

  local function check(line, want_ran, want_said, what)
    local got_ran, got_said = ex(line)
    eq(got_ran, want_ran, what .. ": what runs")
    -- the prefix of the verb is not the point here
    eq(
      got_said:find(want_said, 1, true) ~= nil and #said,
      want_said == "" and 0 or 1,
      what .. ": what is said"
    )
  end

  local function complete(line)
    return table.concat(vim.fn.getcompletion(line, "cmdline"), ",")
  end

  local ok, err = pcall(function()
    verb(nil)
    check("LibBangSpec! save", "save!", "", "the route with bang")
    check("LibBangSpec! log 3", "", "no ! allowed: :LibBangSpec log", "a route without")
    eq(said[1].level, vim.log.levels.ERROR, "a route without: an error")
    check(
      "LibBangSpec! log clear",
      "",
      "no ! allowed: :LibBangSpec log clear",
      "the whole subcommand"
    )
    check(
      "LibBangSpec! log x",
      "",
      "no ! allowed: :LibBangSpec log",
      "it comes before the arguments"
    )
    check("LibBangSpec log 3", "log", "", "without the !")
    check("LibBangSpec!", "default!", "", "the bare command is no route")

    -- a verb with an own answer to a stray ! says it once: its route is not asked
    composer.verb("LibBangSpec", {
      routes = {
        { path = { "save" }, bang = true, run = run("save") },
        {
          path = { "log" },
          run = function(ctx)
            if ctx.bang then
              vim.notify("no ! allowed, says the verb LibBangSpec")
            end
          end,
        },
      },
    })
    check("LibBangSpec! log", "", "no ! allowed: :LibBangSpec log", "a verb that refuses it itself")

    verb(true)
    check("LibBangSpec! log 3", "log!", "", "spec.bang = true")
    verb(false)
    local got_ran, _, went, why = ex("LibBangSpec! save")
    eq(got_ran, "", "spec.bang = false: nothing runs")
    eq(not went and why:find("E477", 1, true) ~= nil, true, "spec.bang = false: Neovim refuses it")

    -- completion does not care about the !
    for _, bang in ipairs({ "nil", "true" }) do
      verb(bang == "true" or nil)
      for _, tail in ipairs({ " ", " l", " log ", " save " }) do
        eq(
          complete("LibBangSpec!" .. tail),
          complete("LibBangSpec" .. tail),
          ("completion of '%s', spec.bang = %s"):format(tail, bang)
        )
      end
      eq(complete("LibBangSpec! "), "log,save", "completion: every route")
    end
  end)
  vim.notify = real_notify
  pcall(vim.api.nvim_del_user_command, "LibBangSpec")
  if not ok then
    error(err, 0)
  end
end
