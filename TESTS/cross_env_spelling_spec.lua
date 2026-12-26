-- TESTS/cross_env_spelling_spec.lua -- under Windows `Path` and `PATH` are one variable, but `vim.system` merges the
-- names of `env` as written: an override spelled unlike the inherited variable gave the child both entries, and which
-- one it read was chance. `cross.run.env.spelled` gives an override the inherited spelling.

return function(H)
  local eq, ok = H.eq, H.ok
  ---Two tables with the same content.
  local function same(got, want, msg)
    ok(vim.deep_equal(got, want), msg .. ": " .. vim.inspect(got))
  end
  local env = require("lib.nvim.cross.run.env")

  -- ── the pure part, on any system ──
  local base = { Path = "p", HOME = "h" }
  same(env.spelled({ PATH = "x" }, base, true), { Path = "x" }, "the inherited spelling")
  same(env.spelled({ PATH = false }, base, true), { Path = false }, "a removal too")
  same(env.spelled({ Other = "1" }, base, true), { Other = "1" }, "a name of its own stays")
  local own = { Path = "x" }
  ok(env.spelled(own, base, true) == own, "nothing to change: the same table")
  same(env.spelled({ PATH = "x" }, base, false), { PATH = "x" }, "elsewhere the case counts")
  same(
    env.spelled({ path = "x" }, { Path = "a", PATH = "b" }, true),
    { Path = "x", PATH = "x" },
    "inherited twice: both get the value"
  )
  local fine, err = pcall(env.spelled, { PATH = "1", Path = "2" }, base, true)
  ok(not fine, "two overrides for one variable are an error")
  ok(tostring(err):find('"PATH" and "Path"', 1, true) ~= nil, "which names: " .. tostring(err))
  ok(pcall(env.spelled, { PATH = "1", Path = "2" }, base, false), "elsewhere they are two")
  same(env.overlay(base, { PATH = "x" }, true), { Path = "x", HOME = "h" }, "on top of a table")

  if package.config:sub(1, 1) ~= "\\" then
    H.skipped("env spelling: what the child gets", "names ignore case under Windows only")
    return
  end

  -- ── what a child gets, with a parent variable spelled another way ──
  local name, other = "LIB_SPEC_SPELLING", "Lib_Spec_Spelling"
  vim.env[name] = "parent"
  H.after_spec(function()
    vim.env[name] = nil
  end)
  local set = { "cmd.exe", "/d", "/c", "set lib_spec_spelling" }
  ---The entries the child has, one line each.
  local function entries(out)
    return vim.trim((out or ""):gsub("\r", ""))
  end
  local run_argv = require("lib.nvim.cross.run_argv")
  local run = require("lib.nvim.cross.run")
  local want = name .. "=over"
  for i = 1, 5 do
    local res = run_argv.run_blocking_result(set, nil, { env = { [other] = "over" } })
    eq(entries(res.stdout), want, "run_argv, run " .. i)
    local r =
      run.run_blocking("cmd.exe /d /c set lib_spec_spelling", { env = { [other] = "over" } })
    eq(entries(r.stdout), want, "run_blocking, run " .. i)
    local built =
      vim.system(set, { text = true, env = env.build({ vars = { [other] = "over" } }) }):wait()
    eq(entries(built.stdout), want, "env.build, run " .. i)
  end

  -- a removal and a value in one call
  local removed = run_argv.run_blocking_result(
    { "cmd.exe", "/d", "/c", "set lib_spec_" },
    nil,
    { env = { [other] = "over", LIB_SPEC_NONE = false } }
  )
  eq(entries(removed.stdout), want, "run_argv with a removal")
end
