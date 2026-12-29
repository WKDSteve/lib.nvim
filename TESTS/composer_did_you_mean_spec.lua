-- TESTS/composer_did_you_mean_spec.lua — a mistyped command line is offered corrected.

return function(H)
  local eq = H.eq
  local composer = require("lib.nvim.bindings.usercmd.composer")
  local dym = require("lib.nvim.bindings.usercmd.composer.did_you_mean")

  local ran = {}
  local function run(name)
    return function(ctx)
      ran[#ran + 1] = name .. ":" .. table.concat(ctx.rest or {}, " ")
    end
  end
  -- headless, as every spec run is: registering a verb must leave no autocmd behind
  local function listening()
    local ok, found = pcall(vim.api.nvim_get_autocmds, { group = "LibComposerDidYouMean" })
    return ok and #found or 0
  end
  dym.detach()
  composer.verb("LibDymView", {
    routes = {
      { path = { "start" }, args = { { name = "file", optional = true } }, run = run("start") },
      { path = { "stop" }, run = run("stop") },
      { path = { "log", "clear" }, run = run("clear") },
    },
  })
  composer.verb(
    "LibDymQuiet",
    { did_you_mean = false, routes = { { path = { "go" }, run = run("go") } } }
  )

  eq(listening(), 0, "headless: nothing listens")
  dym.attach(true)

  local s = dym.suggest
  eq(s("LibDymView start!"), nil, "a bang glued to a subcommand is not a slip")
  eq(s("LibDymViwe stop!"), nil, "also with a mistyped verb")
  eq(s("libdymview start"), "LibDymView start", "the case of the verb")
  eq(s("LibDymView star"), "LibDymView start", "a missing last letter")
  eq(s("LibDymView startt a.md"), "LibDymView start a.md", "a surplus letter, the argument stays")
  eq(
    s("LibDymViwe! Log claer"),
    "LibDymView! log clear",
    "verb and both subcommands, the bang stays"
  )
  eq(s("'<,'>libdymview  start  x y"), "'<,'>LibDymView  start  x y", "range and blanks stay")
  eq(s("LibDymView start"), nil, "nothing to correct")
  eq(s("LibDymView start stpo"), nil, "an argument is not corrected")
  eq(s("LibDymView sto"), "LibDymView stop", "the one closest")
  eq(s("LibDymView st"), nil, "too short to guess")
  eq(s("LibDymView nonsense"), nil, "too far off")
  eq(s("libdymquiet go"), nil, "a verb that opted out")
  eq(s("write"), nil, "other commands are left alone")

  -- Typed for real: the line is held back, asked about, and run only on yes.
  local real_ask, asked, answer = dym.ask, {}, true
  dym.ask = function(fixed, on_answer)
    asked[#asked + 1] = fixed
    on_answer(answer)
  end

  local function typed(line)
    ran, asked = {}, {}
    vim.api.nvim_feedkeys(":" .. line .. "\r", "xt", false)
    vim.wait(500, function()
      return #asked > 0
    end, 5)
    -- the corrected line waits in the typeahead, which a script runs only when told to
    vim.api.nvim_feedkeys("", "x", false)
    return table.concat(asked, "|"), table.concat(ran, "|")
  end

  local q, r = typed("libdymview star a.md")
  eq(q, "LibDymView start a.md", "asked about the corrected line")
  eq(r, "start:", "yes runs it")
  eq(vim.fn.histget(":", -1), "LibDymView start a.md", "the corrected line is in the history")

  answer = false
  q, r = typed("LibDymView stpo")
  eq(q, "LibDymView stop", "asked")
  eq(r, "", "no runs nothing")

  -- a line that a mapping or a macro types is not the user's slip
  answer = true
  vim.keymap.set("n", "Q", ":LibDymView stpo<CR>")
  ran, asked = {}, {}
  vim.api.nvim_feedkeys("Q", "xt", false)
  vim.wait(100)
  eq(table.concat(asked, "|"), "", "a mapping: nothing is asked")
  vim.keymap.del("n", "Q")
  vim.fn.setreg("q", ":LibDymView stpo\r")
  vim.api.nvim_feedkeys("@q", "xt", false)
  vim.wait(100)
  eq(table.concat(asked, "|"), "", "a macro: nothing is asked")

  composer.setup({ did_you_mean = false })
  answer = true
  q = typed("libdymview start")
  eq(q, "", "switched off: nothing is asked")
  composer.setup({ did_you_mean = true })

  dym.ask = real_ask
  dym.detach()
  eq(listening(), 0, "detached")
  pcall(vim.api.nvim_del_user_command, "LibDymView")
  pcall(vim.api.nvim_del_user_command, "LibDymQuiet")
end
