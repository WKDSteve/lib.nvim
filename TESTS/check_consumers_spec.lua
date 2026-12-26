-- TESTS/check_consumers_spec.lua -- scripts/check_consumers.lua, run as a real child Neovim with a stand-in for
-- `testing conformance`, a lib repository of two commits and one consumer.
--
-- The rule it holds: only a finding the candidate adds stops it. A consumer that was red before does not, a finding
-- that does not come back does not, and a run without a report is "could not run", never green.

return function(H)
  local dir = vim.fn.tempname()
  H.after_spec(function()
    vim.fn.delete(dir, "rf")
  end)

  local function write(path, text)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
  end

  local function git(repo, ...)
    local cmd = { "git", "-C", repo, "-c", "user.name=spec", "-c", "user.email=spec@invalid" }
    vim.list_extend(cmd, { "-c", "commit.gpgsign=false", "-c", "core.hooksPath=none", ... })
    local r = vim.system(cmd, { text = true }):wait()
    assert(r.code == 0, "git " .. table.concat({ ... }, " ") .. ": " .. tostring(r.stderr))
  end

  -- the findings are what the lib of the run says in `findings.txt`: one `id level message` per line; the consumer
  -- adds what it is red with on every lib
  local RUNNER = [=[
local lib = vim.env.LIB_NVIM_DIR
local consumer = _G.arg[2]
local function lines(path)
  local f = io.open(path, "rb")
  if not f then
    return {}
  end
  local text = f:read("*a")
  f:close()
  return vim.split((text:gsub("\r", "")), "\n", { trimempty = true })
end
if lines(lib .. "/findings.txt")[1] == "broken" then
  os.exit(3)
end
local by_id, checks = {}, {}
local all = vim.list_extend(lines(lib .. "/findings.txt"), lines(consumer .. "/own.txt"))
for _, line in ipairs(all) do
  local id, level, message = line:match("^(%S+) (%S+) (.*)$")
  if id and level == "note" then
    by_id[id] = by_id[id] or { id = id, status = "pass", findings = {} }
    by_id[id].notes = { message }
  elseif id then
    by_id[id] = by_id[id] or { id = id, status = "warn", findings = {} }
    if level == "error" then
      by_id[id].status = "fail"
    end
    table.insert(by_id[id].findings, { level = level, message = message:gsub("HERE", consumer) })
  end
end
checks[1] = { id = "K1", status = "pass", findings = {} }
for _, check in pairs(by_id) do
  checks[#checks + 1] = check
end
io.stdout:write(vim.json.encode({ checks = checks }))
]=]

  write(dir .. "/runner.lua", RUNNER)

  local repos = dir .. "/repos"
  local consumer = repos .. "/one.nvim"
  write(consumer .. "/own.txt", "K4 error was red before in HERE\n")
  git(consumer, "init", "-q")
  git(consumer, "add", "-A")
  git(consumer, "commit", "-qm", "consumer")

  -- the lib: the script is read from the repository it checks
  local lib = dir .. "/lib"
  local script = assert(io.open(vim.fn.getcwd() .. "/scripts/check_consumers.lua", "rb")):read("*a")
  write(lib .. "/scripts/check_consumers.lua", script)
  write(lib .. "/findings.txt", "")
  git(lib, "init", "-q")
  -- as on a hosted Windows runner: the export then has CRLF line ends, whatever this machine is set to
  git(lib, "config", "core.autocrlf", "true")
  git(lib, "add", "-A")
  git(lib, "commit", "-qm", "base")
  git(lib, "tag", "base")

  local function commit(findings)
    write(lib .. "/findings.txt", findings)
    git(lib, "commit", "-qam", "candidate")
  end

  local function check()
    -- as on a hosted runner: no $REPOS_DIR, `--repos=` alone says where the repositories are
    local repos_dir = vim.env.REPOS_DIR
    vim.env.REPOS_DIR = nil
    local r = vim
      .system({
        vim.v.progpath,
        "-n",
        "-i",
        "NONE",
        "--headless",
        "-u",
        "NONE",
        "-l",
        lib .. "/scripts/check_consumers.lua",
        "--base=base",
        "--consumers=one.nvim",
        "--repos=" .. repos,
        "--testing=" .. dir .. "/runner.lua",
      }, { text = true })
      :wait()
    vim.env.REPOS_DIR = repos_dir
    return r.code, (r.stdout or "") .. (r.stderr or "")
  end

  commit("K8 warn only a warning\n")
  local code, out = check()
  H.ok(code == 0, "a finding every lib has stops nothing: " .. out)
  H.ok(out:find("1 red before", 1, true), "what was red before is counted: " .. out)

  commit("K11 error new global: FOO\n")
  code, out = check()
  H.ok(code == 1, "a new finding stops: " .. out)
  H.ok(out:find("RED   one.nvim", 1, true), "the consumer is named: " .. out)
  H.ok(out:find("K11 new global: FOO", 1, true), "the finding is named: " .. out)
  H.ok(not out:find("K4 ", 1, true), "what was red before is not listed: " .. out)

  commit("K11 note `_G.__store` is a global of the dependency lib-candidate\n")
  code, out = check()
  H.ok(code == 1, "a global of lib stops, though the consumer is not blamed: " .. out)
  H.ok(out:find("K11 new global of lib.nvim: _G.__store", 1, true), "the global is named: " .. out)

  commit("broken\n")
  code, out = check()
  H.ok(code == 3, "no report is 'could not run', not green: " .. out)
end
