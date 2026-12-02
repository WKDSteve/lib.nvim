-- TESTS/git_session_env_spec.lua — a Neovim that git started as its editor
--
-- `git commit` (and a `reword` in `rebase -i`, a hook, `git --git-dir=...`)
-- hands its editor GIT_INDEX_FILE, GIT_AUTHOR_*, GIT_PREFIX, ... for that one
-- command. Every git this Neovim runs would inherit them: an `add` in another
-- repository would write into the commit's index, a commit would carry the
-- frozen author. lib.nvim.git runs without them (`session_env`), on top of
-- run_argv's `env[name] = false`. Against real throwaway repositories, with the
-- variables set in this process only while a call starts.

local dir_of = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

-- Module level: the cleanup at the bottom must run also after a failed assertion.
local F_ref = nil
local restore_ref = nil

local function run(H)
  local git = require("lib.nvim.git")
  local ra = require("lib.nvim.cross.run_argv")
  local uv = vim.uv or vim.loop
  local F = dofile(dir_of .. "git_fixture.lua")(H)
  F_ref = F

  --- Set variables in this process; the returned function puts the old values back.
  ---@param vars table<string, string>
  ---@return fun()
  local function setenv(vars)
    local old = {}
    for k, v in pairs(vars) do
      old[k] = uv.os_getenv(k) or false
      uv.os_setenv(k, v)
    end
    local function restore()
      for k, v in pairs(old) do
        if v then
          uv.os_setenv(k, v)
        else
          uv.os_unsetenv(k)
        end
      end
      restore_ref = nil
    end
    restore_ref = restore
    return restore
  end

  ---@param suffix string
  ---@return string dir
  local function repo(suffix)
    local dir = F.init(suffix)
    local hooks = dir .. "/.git/hooks"
    vim.fn.mkdir(hooks, "p")
    for _, kv in ipairs({
      { "user.name", "lib-nvim-spec" },
      { "user.email", "spec@example.invalid" },
      { "commit.gpgsign", "false" },
      { "core.autocrlf", "false" },
      { "core.hooksPath", hooks },
    }) do
      F.git(dir, { "config", kv[1], kv[2] })
    end
    return dir
  end

  -- ── run_argv: env[name] = false ────────────────────────────────────────
  H.eq(ra._resolve_env(nil), nil, "resolve_env: no env, nothing to do")
  local plain = { LIBNVIM_SPEC_X = "1" }
  local same, clear = ra._resolve_env(plain)
  H.ok(same == plain and clear == nil, "resolve_env: without a removal the table goes as it is")

  local restore = setenv({ LIBNVIM_SPEC_DROP = "x", LIBNVIM_SPEC_KEEP = "y" })
  local env
  env, clear = ra._resolve_env({ LIBNVIM_SPEC_DROP = false, LIBNVIM_SPEC_NEW = "z" })
  restore()
  H.eq(clear, true, "resolve_env: a removal builds the whole environment (clear_env)")
  H.eq(env.LIBNVIM_SPEC_DROP, nil, "resolve_env: the name mapped to false is gone")
  H.eq(env.LIBNVIM_SPEC_KEEP, "y", "resolve_env: the rest is inherited")
  H.eq(env.LIBNVIM_SPEC_NEW, "z", "resolve_env: and the other entries are set")
  H.ok((env.PATH or env.Path) ~= nil, "resolve_env: PATH is still there")

  H.with_patched(ra, "_windows_names", true, function()
    local r = setenv({ LIBNVIM_SPEC_CASE = "x" })
    local e = ra._resolve_env({ libnvim_spec_case = false })
    r()
    for name in pairs(e) do
      H.ok(name:upper() ~= "LIBNVIM_SPEC_CASE", "resolve_env: on Windows any spelling is removed")
    end
  end)

  -- the child really runs without it
  restore = setenv({ GIT_AUTHOR_NAME = "inherited author" })
  -- The identity from `-c`: a runner without a global user.name must not fail the call.
  local res = ra.run_blocking_result({
    "git",
    "-c",
    "user.name=config author",
    "-c",
    "user.email=x@example.invalid",
    "var",
    "GIT_AUTHOR_IDENT",
  }, nil, { env = { GIT_AUTHOR_NAME = false } })
  restore()
  H.ok(
    res.ok and res.stdout:find("^config author ") ~= nil,
    ("run_argv: the removed variable does not reach git, got %s"):format(vim.inspect(res))
  )

  -- ── lib.nvim.git.session_env ───────────────────────────────────────────
  restore = setenv({ GIT_INDEX_FILE = "x" })
  local names = git.session_env()
  restore()
  H.eq(#names, 0, "session_env: without GIT_PREFIX git did not start us; nothing is removed")

  local a, b = repo("-session-a"), repo("-session-b")
  F.write(a .. "/a.txt", "a\n")
  F.git(a, { "add", "a.txt" })
  F.git(a, { "commit", "-q", "-m", "a" })
  F.write(b .. "/b.txt", "b\n")
  local foreign_index = a .. "/.git/foreign-index"

  -- What `git --git-dir=<a> commit` hands its editor.
  local SESSION = {
    GIT_PREFIX = "sub/",
    GIT_INDEX_FILE = foreign_index,
    GIT_DIR = a .. "/.git",
    GIT_WORK_TREE = ".",
    GIT_AUTHOR_NAME = "someone else",
    GIT_AUTHOR_EMAIL = "else@example.invalid",
    GIT_AUTHOR_DATE = "@1000000000 +0000",
    GIT_REFLOG_ACTION = "rebase (reword)",
  }

  restore = setenv(SESSION)
  names = git.session_env()
  local staged
  git.stage_async({ "b.txt" }, { dir = b }, function(ok, err)
    staged = { ok = ok, err = err }
  end)
  restore()
  H.eq(
    table.concat(names, ","),
    table.concat({
      "GIT_AUTHOR_DATE",
      "GIT_AUTHOR_EMAIL",
      "GIT_AUTHOR_NAME",
      "GIT_DIR",
      "GIT_INDEX_FILE",
      "GIT_PREFIX",
      "GIT_REFLOG_ACTION",
      "GIT_WORK_TREE",
    }, ","),
    "session_env: every inherited variable of the editor session, sorted"
  )
  vim.wait(60000, function()
    return staged ~= nil
  end, 10)
  H.ok(staged and staged.ok, ("stage: ok, got %s"):format(vim.inspect(staged)))
  H.eq(F.git(b, { "status", "--porcelain" }), "A  b.txt", "stage: into b's own index")
  H.eq(vim.uv.fs_stat(foreign_index), nil, "stage: the inherited index was not written")

  restore = setenv(SESSION)
  local committed
  git.commit_async("b", { dir = b }, function(ok, err)
    committed = { ok = ok, err = err }
  end)
  restore()
  vim.wait(60000, function()
    return committed ~= nil
  end, 10)
  H.ok(committed and committed.ok, ("commit: ok, got %s"):format(vim.inspect(committed)))
  local ident = F.git(b, { "log", "-1", "--format=%an %at" })
  local who, at = ident:match("^(.-) (%d+)$")
  H.eq(who, "lib-nvim-spec", "commit: the repository's own author, not the inherited one")
  H.ok(tonumber(at) > 1000000000 + 86400, ("commit: a fresh author date, got %s"):format(ident))
  H.eq(F.git(a, { "log", "--oneline" }):match("^%x+ a$") ~= nil, true, "a: untouched")

  -- blocking runners too, and an explicit opts.env entry wins
  restore = setenv(SESSION)
  local top = git.run({ "rev-parse", "--absolute-git-dir" }, { dir = b })
  local forced = git.run(
    { "rev-parse", "--absolute-git-dir" },
    { dir = b, env = { GIT_DIR = a .. "/.git" } }
  )
  restore()
  local function norm(p)
    return vim.fs.normalize(vim.trim(p)):lower()
  end
  H.eq(
    norm(top.stdout),
    norm(F.git(b, { "rev-parse", "--absolute-git-dir" })),
    "run: b's own git dir"
  )
  -- Compared with git's own spelling of a's git dir: on a Windows runner the temp path holds an
  -- 8.3 short name (RUNNER~1) that git reports long (runneradmin).
  H.eq(
    norm(forced.stdout),
    norm(F.git(a, { "rev-parse", "--absolute-git-dir" })),
    "run: an explicit GIT_DIR wins"
  )
end

return function(H)
  local ok, err = pcall(run, H)
  if restore_ref then
    restore_ref()
  end
  if F_ref then
    F_ref.cleanup()
    F_ref = nil
  end
  if not ok then
    error(err, 0)
  end
end
