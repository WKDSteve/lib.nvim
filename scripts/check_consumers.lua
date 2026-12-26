-- scripts/check_consumers.lua -- does a lib.nvim commit turn a consumer red that was green before?
--
-- Runs `testing conformance` (which loads every module of the plugin on its own, K1, and watches load and setup) on a
-- few consumer plugins with the candidate commit of lib.nvim as `$LIB_NVIM_DIR`. Where that shows a finding, the same
-- consumer runs against the base commit too: only what the candidate adds stops it. Both sides are exports of commits
-- (`git archive`), so no checkout is changed and uncommitted work plays no part. From the repo root:
--
--   nvim -n -i NONE --headless -u NONE -l scripts/check_consumers.lua [--candidate=HEAD] [--base=origin/ci-verified]
--     [--consumers=emojis.nvim,tasks.nvim,hover.nvim] [--repos=<dir>] [--testing=<testing.lua>] [--skip=K10,K16]
--
-- Exit codes: 0 nothing new, 1 a consumer is red because of the candidate, 2 usage, 3 a run could not happen.

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local opts = {
  candidate = "HEAD",
  base = "origin/ci-verified",
  consumers = "emojis.nvim,tasks.nvim,hover.nvim",
  repos = vim.env.REPOS_DIR,
  testing = nil,
  -- K10 measures time (red under load), K16 asks about the vault: neither says anything about lib.nvim
  skip = "K10,K16",
}
-- `repos` and `testing` have no value of their own when the environment names none
local known =
  { candidate = true, base = true, consumers = true, repos = true, testing = true, skip = true }
for _, a in ipairs(_G.arg or {}) do
  local key, value = a:match("^%-%-([%a]+)=(.*)$")
  if not key or not known[key] then
    io.stderr:write("check_consumers: unexpected argument " .. a .. "\n")
    os.exit(2)
  end
  opts[key] = value
end
if not opts.repos or opts.repos == "" then
  io.stderr:write("check_consumers: --repos=<dir> or $REPOS_DIR is needed\n")
  os.exit(2)
end
opts.testing = opts.testing
  or vim.fs.joinpath(
    vim.env.TESTING_NVIM_DIR or vim.fs.joinpath(opts.repos, "testing.nvim"),
    "scripts",
    "testing.lua"
  )

-- beside the repositories, not under the temp folder of the system: testing.nvim runs the code of a consumer only
-- below a root the person trusts (`$TESTING_TRUST_ROOTS`), and this script does not override that
local tmp = vim.fs.joinpath(
  vim.fs.normalize(opts.repos),
  (".tmp-check-consumers-%d-%d"):format(vim.uv.os_getpid(), os.time())
)
vim.fn.mkdir(tmp, "p")

local function finish(code)
  vim.fn.delete(tmp, "rf")
  os.exit(code)
end

local function cannot(message)
  io.stdout:write("check_consumers: could not run: " .. message .. "\n")
  finish(3)
end

---Write the files of `ref` of the repository `repo` to `into`.
local function export(repo, ref, into)
  vim.fn.mkdir(into, "p")
  local tar = into .. ".tar"
  local r = vim
    .system({ "git", "-C", repo, "archive", "--format=tar", "-o", tar, ref }, { text = true })
    :wait()
  if r.code ~= 0 then
    cannot(("git archive %s in %s: %s"):format(ref, repo, vim.trim(r.stderr or "")))
  end
  -- relative names: a tar of GNU reads `C:` as a host
  r = vim
    .system({ "tar", "-xf", "../" .. vim.fs.basename(tar) }, { cwd = into, text = true })
    :wait()
  if r.code ~= 0 then
    cannot("tar: " .. vim.trim(r.stderr or ""))
  end
  vim.fn.delete(tar)
end

---The findings of one run, as a set of lines that do not change from run to run.
local function reds(consumer, lib)
  local cmd = { vim.v.progpath, "-n", "-i", "NONE", "--headless", "-u", "NONE", "-l", opts.testing }
  vim.list_extend(cmd, { "conformance", consumer, "--json" })
  for id in opts.skip:gmatch("[^,]+") do
    vim.list_extend(cmd, { "--skip", id })
  end
  local r = vim.system(cmd, { text = true, env = { LIB_NVIM_DIR = lib }, timeout = 600000 }):wait()
  local out = r.stdout or ""
  local ok, doc = pcall(vim.json.decode, out:sub(out:find("{", 1, true) or 1))
  if not ok or type(doc) ~= "table" or type(doc.checks) ~= "table" or #doc.checks == 0 then
    cannot(
      ("no report for %s (exit %d): %s"):format(
        consumer,
        r.code,
        vim.trim(r.stderr or ""):sub(-300)
      )
    )
  end
  local set = {}
  for _, check in ipairs(doc.checks) do
    local named = false
    -- K11 does not blame a consumer for a global of its dependency, it notes it; here the dependency is what is on trial
    for _, note in ipairs(check.notes or {}) do
      local name = tostring(note):match("^`_G%.(.-)` is a global of the dependency lib")
      if name then
        set[check.id .. " new global of lib.nvim: _G." .. name] = true
      end
    end
    for _, f in ipairs(check.findings or {}) do
      if f.level == "error" then
        -- the path of the exports and numbers differ between two runs of the same fault
        local message = tostring(f.message):gsub("\\", "/")
        message = message:gsub(vim.pesc((tmp:gsub("\\", "/"))), "<tmp>")
        message = message:gsub("<tmp>/lib%-%a+", "<lib>"):gsub("%d+", "N")
        set[check.id .. " " .. message] = true
        named = true
      end
    end
    if not named and (check.status == "fail" or check.status == "error") then
      set[check.id .. " " .. check.status] = true
    end
  end
  return set
end

local lib =
  { base = vim.fs.joinpath(tmp, "lib-base"), candidate = vim.fs.joinpath(tmp, "lib-candidate") }
export(root, opts.candidate, lib.candidate)
export(root, opts.base, lib.base)

local bad = 0
for name in opts.consumers:gmatch("[^,]+") do
  local started = vim.uv.hrtime()
  local repo = vim.fs.joinpath(opts.repos, name)
  local head =
    vim.system({ "git", "-C", repo, "rev-parse", "--verify", "-q", "origin/HEAD" }):wait()
  -- the folder keeps the name of the plugin: the checks read it
  local consumer = vim.fs.joinpath(tmp, "consumers", name)
  export(repo, head.code == 0 and "origin/HEAD" or "HEAD", consumer)

  local now = reds(consumer, lib.candidate)
  local new, old = {}, 0
  if next(now) then
    local before = reds(consumer, lib.base)
    for line in pairs(now) do
      if before[line] then
        old = old + 1
      else
        new[#new + 1] = line
      end
    end
    if #new > 0 then
      -- once more: a finding that does not come back is not the candidate's
      local again = reds(consumer, lib.candidate)
      new = vim.tbl_filter(function(line)
        return again[line] == true
      end, new)
    end
  end
  table.sort(new)
  local seconds = math.floor((vim.uv.hrtime() - started) / 1e9 + 0.5)
  io.stdout:write(
    ("%s %s (%d s%s)\n"):format(
      #new > 0 and "RED  " or "ok   ",
      name,
      seconds,
      old > 0 and ", " .. old .. " red before" or ""
    )
  )
  for _, line in ipairs(new) do
    io.stdout:write("       " .. line .. "\n")
  end
  bad = bad + (#new > 0 and 1 or 0)
end

if bad > 0 then
  io.stdout:write(
    ("check_consumers: %d consumer(s) red with %s, green with %s\n"):format(
      bad,
      opts.candidate,
      opts.base
    )
  )
end
finish(bad > 0 and 1 or 0)
