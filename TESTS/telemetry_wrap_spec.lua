-- Test code: when something here comes back nil -- a `pcall(require, ...)`,
-- a fixture read, a uv handle -- this file must crash and name it. The nil
-- guards LuaLS asks for below would hide the very failure it exists to report.
---@diagnostic disable: need-check-nil
-- TESTS/telemetry_wrap_spec.lua — lib.strategies.telemetry_wrap
--
-- The one piece of the old lib.nvim.telemetry test suite that could not move
-- with the rest of it to runtime-analysis.nvim: this specifically exercises
-- `require("lib")`'s own metatable-hidden aggregate, which only exists here.
-- Covers the round-trip this module exists for: `setup()` enumerating the
-- aggregate despite the metatable (`control.keys()`) and installing real
-- dispatchers over real lib.nvim functions, a real call being counted, and
-- `teardown()` restoring the aggregate byte-for-byte -- the same
-- identity-restore property every other telemetry test asserts, just against
-- `require("lib")` specifically instead of a plain table.

return function(H)
  local telemetry_wrap = require("lib.strategies.telemetry_wrap")
  local control = require("lib.strategies.control")
  local lib = require("lib")

  local original_trim = lib.trim

  -- a throwing function inside a wrapped submodule table (removed again below)
  rawset(lib.dict, "spec_boom", function()
    error("boom", 0)
  end)

  -- the wrapper is runtime-analysis.nvim's telemetry (an optional dependency, checked out by the CI): without it
  -- setup() returns nil on purpose, and there is nothing to check here
  if not pcall(require, "runtime-analysis.telemetry") then
    rawset(lib.dict, "spec_boom", nil)
    print(
      "n/a  runtime-analysis.nvim is not on the runtimepath: the telemetry wrapper is not checked here"
    )
    return
  end
  local inst = telemetry_wrap.setup({ namespace = "spec.telemetry_wrap", persist = false })
  H.ok(inst ~= nil, "setup() returns the instance it created")

  local keys = control.keys(lib)
  local has_trim = false
  for _, k in ipairs(keys) do
    if k == "trim" then
      has_trim = true
    end
  end
  H.ok(has_trim, "special-handler keys included, not just MODULE_MAP")

  H.ok(
    lib.trim ~= original_trim,
    'setup() wraps AND starts -- the dispatcher is already installed over the real require("lib") aggregate'
  )
  H.eq(lib.trim("  x  "), "x", "the wrapper is transparent -- a real call still behaves correctly")

  -- errors are counted by default, like `telemetry.auto()`
  H.ok(not pcall(lib.dict.spec_boom), "the wrapper rethrows the error")
  local boom_entry
  for _, e in ipairs(inst.report().entries) do
    if e.key == "dict.spec_boom" then
      boom_entry = e
    end
  end
  H.ok(boom_entry ~= nil, "the throwing function was counted")
  H.eq(boom_entry and boom_entry.errors, 1, "setup() counts thrown errors by default")

  local found = nil
  for _, e in ipairs(inst.report().entries) do
    if e.key == "trim" then
      found = e
    end
  end
  H.ok(found ~= nil, 'the real call through require("lib") was counted')
  H.eq(found.calls, 1, "exactly once")

  H.eq(
    telemetry_wrap.setup({ namespace = "spec.telemetry_wrap", persist = false }),
    inst,
    "a second setup() before teardown() returns the SAME instance, not a second live one"
  )

  telemetry_wrap.teardown()
  rawset(lib.dict, "spec_boom", nil)
  H.eq(lib.trim, original_trim, "teardown() restores the original object exactly")
  H.eq(rawget(lib, "trim"), nil, "...and removes the rawset materialization")
  H.eq(
    lib.trim,
    original_trim,
    "...and the metatable still resolves it to the same function afterward"
  )

  local ok_noop = pcall(telemetry_wrap.teardown)
  H.eq(ok_noop, true, "a second teardown() with nothing set up is a no-op, not an error")

  -- ----------------------------------------------- the module behind a key
  -- Without a module telemetry stores a key nobody can place: `trim` is a name
  -- of the aggregate, and `lib.lua.strings` only passes the function on.
  local wrapped = telemetry_wrap.setup({ namespace = "spec.telemetry_wrap.ids", persist = false })
  local modules = wrapped.resolved_modules()
  H.eq(modules.trim, "lib.lua.strings.core", "a function of the aggregate names its module")
  H.eq(modules["strings.trim"], "lib.lua.strings.core", "a function a module only passes on too")
  H.eq(modules["dict.keys"], "lib.lua.tables.dict", "a function of a submodule table")
  H.eq(modules.is_dir, "lib.nvim.fs.is_dir", "a module that is a function")
  local without = {}
  for _, key in ipairs(wrapped.wrapped_keys()) do
    if not modules[key] then
      without[#without + 1] = key
    end
  end
  H.eq(table.concat(without, " "), "", "no wrapped key is without a module")
  telemetry_wrap.teardown()

  -- A function from outside lib.nvim has the module of the table it was found in.
  rawset(lib.dict, "spec_outside", vim.deepcopy)
  wrapped = telemetry_wrap.setup({ namespace = "spec.telemetry_wrap.outside", persist = false })
  H.eq(
    wrapped.resolved_modules()["dict.spec_outside"],
    "lib.lua.tables.dict",
    "a function defined elsewhere names the module that offers it"
  )
  telemetry_wrap.teardown()
  rawset(lib.dict, "spec_outside", nil)

  -- ------------------------------------------ the caller's own options hold
  local some = telemetry_wrap.setup({
    namespace = "spec.telemetry_wrap.filter",
    persist = false,
    wrap_opts = {
      except = { "snake_case" },
      filter = function(name)
        return name == "kebab_case" or name == "snake_case"
      end,
    },
  })
  H.eq(
    table.concat(some.wrapped_keys(), " "),
    "kebab_case strings.kebab_case",
    "filter and except of the caller still decide what is wrapped"
  )
  telemetry_wrap.teardown()
  local fixed = telemetry_wrap.setup({
    namespace = "spec.telemetry_wrap.fixed",
    persist = false,
    wrap_opts = { module_id = "given" },
  })
  H.eq(fixed.resolved_modules().trim, "given", "a module_id of the caller is not replaced")
  telemetry_wrap.teardown()

  -- --------------------------------- what a wrapped function hands through
  local function returned(...)
    return select("#", ...), ...
  end
  local thrown = setmetatable({}, {
    __tostring = function()
      return "thrown"
    end,
  })
  rawset(lib.dict, "spec_nils", function(...)
    return nil, 2, nil, select("#", ...), nil
  end)
  rawset(lib.dict, "spec_throw", function()
    error(thrown)
  end)
  rawset(lib.dict, "spec_trace", function()
    return debug.traceback("", 1)
  end)
  local _, plain_trace = lib.dict.spec_trace():gsub("\n", "")
  for _, count_errors in ipairs({ true, false }) do
    telemetry_wrap.setup({
      namespace = "spec.telemetry_wrap.through",
      persist = false,
      errors = count_errors,
    })
    local mode = count_errors and " (errors counted)" or " (counting only)"
    local n, a, b, c, d, e = returned(lib.dict.spec_nils(nil, 1, nil))
    H.eq(n, 5, "every return value comes back, a trailing nil included" .. mode)
    H.ok(
      a == nil and b == 2 and c == nil and d == 3 and e == nil,
      "nils in the middle stay" .. mode
    )
    local ok_call, err = pcall(lib.dict.spec_throw)
    H.ok(not ok_call and err == thrown, "a thrown table arrives as the same table" .. mode)
    if not count_errors then
      local _, wrapped_trace = lib.dict.spec_trace():gsub("\n", "")
      H.eq(wrapped_trace, plain_trace, "counting adds no line to a stack trace" .. mode)
    end
    telemetry_wrap.teardown()
  end
  for _, name in ipairs({ "spec_nils", "spec_throw", "spec_trace" }) do
    rawset(lib.dict, name, nil)
  end

  -- ---------------------------------------- counts stored before the modules
  -- The old wrapper stored the same keys without a module. The new one goes on
  -- counting under them: one entry per function, with the sum.
  local telemetry = require("runtime-analysis.telemetry")
  local dir, namespace = vim.fn.tempname(), "spec.telemetry_wrap.stored"
  vim.fn.mkdir(dir, "p")
  local old = telemetry.new({ namespace = namespace, dir = dir })
  old.wrap(lib.strings, "strings")
  old.start()
  lib.strings.trim(" a ")
  lib.strings.trim(" b ")
  old.stop()
  old.flush()
  old.unwrap()
  local before = telemetry.load(namespace, { dir = dir })
  H.eq(before.functions["strings.trim"].calls, 2, "the store of the old wrapper has its calls")
  H.eq(before.modules["strings.trim"], nil, "and no module for them")

  local new = telemetry_wrap.setup({ namespace = namespace, dir = dir })
  lib.strings.trim(" c ")
  new.flush()
  telemetry_wrap.teardown()
  local after = telemetry.load(namespace, { dir = dir })
  H.eq(after.functions["strings.trim"].calls, 3, "old and new calls are one count, none twice")
  H.eq(after.modules["strings.trim"], "lib.lua.strings.core", "and the key has its module now")
  local entries = 0
  for key in pairs(after.functions) do
    if key:find("trim", 1, true) then
      entries = entries + 1
    end
  end
  H.eq(entries, 1, "no second entry for the same function")
  vim.fn.delete(dir, "rf")

  -- --------------------------------- process starts per program and caller
  -- `vim.system` is a double: no process is started.
  local run_argv = require("lib.nvim.cross.run_argv")
  H.eq(run_argv._probe.start_with, nil, "nothing is measured without setup()")

  local spawn_dir = vim.fn.tempname()
  vim.fn.mkdir(spawn_dir, "p")
  local orig_system = vim.system
  local started, refuse = {}, false
  vim.system = function(cmd, _, on_exit)
    if refuse then
      error("ENOENT: spec double", 0)
    end
    started[#started + 1] = cmd
    on_exit({ code = 0, signal = 0, stdout = "out", stderr = "" })
    return { pid = 0 }
  end

  -- a caller whose source lies in the `lua/` tree of a plugin
  local from_plugin = assert(
    loadstring(
      "local run_argv, cmd, done = ...; run_argv.run_async_captured(cmd, done)",
      "@/elsewhere/spec.nvim/lua/spec_plugin/init.lua"
    )
  )

  local ok_spawns, spawn_err = pcall(function()
    telemetry_wrap.setup({ namespace = "spec.telemetry_wrap.spawned", dir = spawn_dir })
    local answers = {}
    local function done(ok_, out, code)
      answers[#answers + 1] = { ok = ok_, out = out, code = code }
    end
    local commands = {
      { "/opt/tools/Git.EXE", "--token=abc" },
      { "git", "status" },
      { "git status --porcelain" },
    }
    for _, cmd in ipairs(commands) do
      from_plugin(run_argv, cmd, done)
    end
    refuse = true
    from_plugin(run_argv, { "nowhere" }, done)
    vim.wait(2000, function()
      return #answers == 4
    end, 10)

    H.eq(#answers, 4, "every run is answered")
    H.ok(answers[1].ok and answers[1].out == "out", "a measured run gives the same result")
    H.eq(started[1], commands[1], "the command reaches vim.system untouched")
    H.eq(answers[4].code, -1, "a spawn that fails is still a failed run")
    H.ok(
      answers[4].out:find("ENOENT: spec double", 1, true) ~= nil,
      "with the reason of vim.system"
    )

    telemetry_wrap.teardown()
    H.eq(run_argv._probe.start_with, nil, "teardown() takes the seam out again")

    local stored =
      require("runtime-analysis.telemetry").load("spec.telemetry_wrap.spawned.spawns", {
        dir = spawn_dir,
      }).functions
    local keys_found = vim.tbl_keys(stored)
    table.sort(keys_found)
    H.eq(
      table.concat(keys_found, " "),
      "?@spec_plugin git@spec_plugin nowhere@spec_plugin",
      "one key per program and plugin: no directory, no argument"
    )
    H.eq(stored["git@spec_plugin"].calls, 2, "starts are counted per program")
    H.eq(stored["git@spec_plugin"].timing.n, 2, "and timed")
  end)

  telemetry_wrap.teardown()
  vim.system = orig_system
  vim.fn.delete(spawn_dir, "rf")
  if not ok_spawns then
    error(spawn_err, 0)
  end
end
