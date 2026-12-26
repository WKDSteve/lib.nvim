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
  local none, err = env.spelled({ PATH = "1", Path = "2" }, base, true)
  ok(none == nil, "two values of the caller's own are an error")
  ok(tostring(err):find('"PATH" and "Path"', 1, true) ~= nil, "which names: " .. tostring(err))
  ok(env.spelled({ PATH = "1", Path = "2" }, base, false) ~= nil, "elsewhere they are two")
  ok(env.spelled({ Aa = "1", AA = "2" }, {}, true) == nil, "new names too")
  -- two spellings that are no mistake
  same(env.spelled({ PATH = "1", Path = "1" }, base, true), { Path = "1" }, "one value: one entry")
  same(env.spelled({ PATH = "1", Path = "1" }, {}, true), { PATH = "1" }, "one value, a new name")
  local twice = { Path = "a", PATH = "b", HOME = "h" }
  local copy = { Path = "a", PATH = "b", HOME = "h" }
  ok(
    env.spelled(copy, twice, true) == copy,
    "a copy of an environment that has both goes on as it is"
  )
  same(
    env.spelled({ Path = "a", PATH = "new" }, twice, true),
    { Path = "new", PATH = "new" },
    "what the caller changed in the copy wins"
  )
  same(
    env.spelled({ Path = "p", PATH = "new" }, base, true),
    { Path = "new" },
    "a copy with one variable set in another spelling"
  )
  same(
    env.spelled({ Path = "x", PATH = "y" }, twice, true),
    { Path = "x", PATH = "y" },
    "both inherited names set by the caller: as it is"
  )
  same(
    env.spelled({ PATH = false, Path = "p" }, base, true),
    { Path = false },
    "removed from a copy"
  )
  same(env.overlay(base, { PATH = "x" }, true), { Path = "x", HOME = "h" }, "on top of a table")

  -- `spelled` without `windows`, and the runner that asks it, from a libuv callback
  do
    local names = { "lib.nvim.cross.run.env", "lib.nvim.cross.platform.is_windows" }
    local kept = {}
    for _, mod in ipairs(names) do
      kept[mod], package.loaded[mod] = package.loaded[mod], nil
    end
    local fresh = require("lib.nvim.cross.run.env")
    local argv_runner = require("lib.nvim.cross.run_argv")
    local done, result
    local timer = assert(vim.uv.new_timer())
    timer:start(0, 0, function()
      result = {
        pcall(function()
          assert(vim.in_fast_event())
          assert(fresh.spelled({ Lib_x = "1" }, { LIB_X = "0" }))
          argv_runner._resolve_env({ Lib_x = "1" })
          argv_runner._resolve_env({ Lib_x = "1", LIB_GONE = false })
        end),
      }
      done = true
    end)
    vim.wait(5000, function()
      return done
    end, 10)
    timer:close()
    for _, mod in ipairs(names) do
      package.loaded[mod] = kept[mod]
    end
    ok(done and result[1], "in a fast event: " .. tostring(result and result[2]))
  end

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
  -- two values of the caller's own come back as a failed start, from every runner
  local clash = { LIB_SPEC_TWICE = "1", Lib_Spec_Twice = "2" }
  local function says(text, label)
    ok(tostring(text):find("one variable", 1, true) ~= nil, label .. ": " .. tostring(text))
  end
  local res = run_argv.run_blocking_result(set, nil, { env = clash })
  ok(not res.ok, "run_blocking_result fails")
  says(res.stderr, "run_blocking_result")
  local fine, output = run_argv.run_blocking_captured(set, nil, { env = clash })
  ok(not fine, "run_blocking_captured fails")
  says(output, "run_blocking_captured")
  local answers = {}
  run_argv.run_async_captured(set, function(done_ok, out_text, code, stderr)
    answers[#answers + 1] = { done_ok, tostring(out_text) .. tostring(stderr), code }
  end, nil, { env = clash })
  local blocking = run.run_blocking("cmd.exe /d /c set lib_spec_spelling", { env = clash })
  ok(blocking.code ~= 0, "run_blocking fails")
  says(blocking.stderr, "run_blocking")
  run.run("cmd.exe /d /c set lib_spec_spelling", function(done_ok, r)
    answers[#answers + 1] = { done_ok, r.stderr, r.code }
  end, { env = clash })
  vim.wait(5000, function()
    return #answers == 2
  end, 10)
  eq(#answers, 2, "both asynchronous runners answer")
  for i, answer in ipairs(answers) do
    ok(answer[1] == false, "asynchronous " .. i .. " fails")
    says(answer[2], "asynchronous " .. i)
  end
end
