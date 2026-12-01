-- TESTS/git_write_spec.lua — lib.nvim.git.{stage,unstage,discard,commit}_async
--
-- The writing verbs of a staging UI (gitsuite.nvim's status panel, the
-- lazygit replacement). Against real throwaway repositories: what is pinned
-- is what git actually did to the index, the work tree and the history.
--
-- Every fixture repository pins its own identity, turns signing off and
-- points `core.hooksPath` at its own `.git/hooks`, so a global signing key or
-- global hooks of the machine running the suite cannot change a result.

local dir_of = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

-- Module level: the cleanup at the bottom must run also after a failed assertion.
local F_ref = nil

local function run(H)
  local git = require("lib.nvim.git")
  local F = dofile(dir_of .. "git_fixture.lua")(H)
  F_ref = F

  --- A repository whose own config wins over the machine's.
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

  --- Start an async call and wait for its answer.
  ---@param start fun(cb: function)
  ---@return table res `{ ok, err, out }` as on_done received them
  ---@return boolean sync whether on_done fired before `start` returned
  local function await(start)
    local res, sync, starting = nil, false, true
    start(function(ok, err, out)
      res = { ok = ok, err = err, out = out }
      if starting then
        sync = true
      end
    end)
    starting = false
    vim.wait(60000, function()
      return res ~= nil
    end, 10)
    H.ok(res ~= nil, "await: on_done was called")
    assert(res, "await: on_done was never called")
    return res, sync
  end

  ---@param path string
  ---@return string|nil
  local function read(path)
    local f = io.open(path, "rb")
    if not f then
      return nil
    end
    local s = f:read("*a")
    f:close()
    return s
  end

  ---@param dir string
  ---@return string porcelain status, sorted lines
  local function status(dir)
    local out = F.git(dir, { "status", "--porcelain", "--untracked-files=all" })
    local lines = vim.split(out, "\n", { trimempty = true })
    table.sort(lines)
    return table.concat(lines, "|")
  end

  -- ── fixture ──────────────────────────────────────────────────────────────
  local r = repo("-git-write")
  F.write(r .. "/a.txt", "one\n")
  F.write(r .. "/b.txt", "bee\n")
  F.write(r .. "/.gitignore", "ign.txt\n")
  F.commit(r, "first")

  -- ── stage_async ──────────────────────────────────────────────────────────
  F.write(r .. "/a.txt", "two\n")
  local res = await(function(cb)
    git.stage_async({ "a.txt" }, { dir = r }, cb)
  end)
  H.eq(res.ok, true, "stage: a modified file is staged")
  H.eq(res.err, nil, "stage: no error on success")
  H.eq(status(r), "M  a.txt", "stage: the change is in the index, nothing left in the work tree")

  os.remove(r .. "/b.txt")
  res = await(function(cb)
    git.stage_async({ "b.txt" }, { dir = r }, cb)
  end)
  H.eq(res.ok, true, "stage: a file deleted from the work tree can be staged")
  H.eq(status(r), "D  b.txt|M  a.txt", "stage: the deletion is staged")

  -- literal file names: `[x].txt` is that file, not the glob that matches x.txt
  F.write(r .. "/x.txt", "x\n")
  F.write(r .. "/[x].txt", "bracket\n")
  F.write(r .. "/ä b.txt", "umlaut\n")
  F.write(r .. "/-d.txt", "dash\n")
  res = await(function(cb)
    git.stage_async({ "[x].txt", "ä b.txt", "-d.txt" }, { dir = r }, cb)
  end)
  H.eq(res.ok, true, "stage: brackets, spaces, umlauts and a leading dash are file names")
  local staged = F.git(r, { "-c", "core.quotepath=false", "diff", "--cached", "--name-only" })
  local names = vim.split(staged, "\n", { trimempty = true })
  table.sort(names)
  H.eq(
    table.concat(names, "|"),
    "-d.txt|[x].txt|a.txt|b.txt|ä b.txt",
    "stage: exactly the named files are staged; the glob did not pick up x.txt"
  )

  -- an absolute path inside the repository works as well
  res = await(function(cb)
    git.stage_async({ r .. "/x.txt" }, { dir = r }, cb)
  end)
  H.eq(res.ok, true, "stage: an absolute path inside the repository is accepted")

  F.write(r .. "/ign.txt", "ignored\n")
  res = await(function(cb)
    git.stage_async({ "ign.txt" }, { dir = r }, cb)
  end)
  H.eq(res.ok, false, "stage: an ignored path fails")
  H.ok(
    type(res.err) == "string" and res.err:find("ignored", 1, true) ~= nil,
    ("stage: git's own reason for the ignored path, got %s"):format(vim.inspect(res.err))
  )

  -- refused before git runs, but answered asynchronously all the same
  for _, case in ipairs({
    { {}, "non-empty list", "an empty list" },
    { "a.txt", "non-empty list", "a string instead of a list" },
    { { "a\nb" }, "invalid path", "a path with a line break" },
    { { "" }, "invalid path", "an empty path" },
    { { a = "x" }, "non-empty list", "a map instead of a list" },
  }) do
    local sync
    res, sync = await(function(cb)
      git.stage_async(case[1], { dir = r }, cb)
    end)
    H.eq(res.ok, false, "stage: refuses " .. case[3])
    H.ok(
      type(res.err) == "string" and res.err:find(case[2], 1, true) ~= nil,
      ("stage: the refusal of %s says %q, got %s"):format(case[3], case[2], vim.inspect(res.err))
    )
    H.eq(sync, false, "stage: the refusal of " .. case[3] .. " is scheduled, not synchronous")
  end

  -- ── unstage_async ────────────────────────────────────────────────────────
  res = await(function(cb)
    git.unstage_async({ "a.txt", "b.txt" }, { dir = r }, cb)
  end)
  H.eq(res.ok, true, "unstage: staged files are unstaged")
  local st = status(r)
  H.ok(
    st:find(" M a.txt", 1, true) ~= nil and st:find(" D b.txt", 1, true) ~= nil,
    ("unstage: the changes are back in the work tree only, got %s"):format(st)
  )
  H.eq(read(r .. "/a.txt"), "two\n", "unstage: the work tree is untouched")

  -- a branch without a first commit (`restore --staged` cannot do this one)
  local fresh = repo("-git-write-unborn")
  F.write(fresh .. "/n.txt", "new\n")
  F.git(fresh, { "add", "n.txt" })
  res = await(function(cb)
    git.unstage_async({ "n.txt" }, { dir = fresh }, cb)
  end)
  H.eq(res.ok, true, "unstage: works before the first commit")
  H.eq(status(fresh), "?? n.txt", "unstage: the new file is untracked again")

  res = await(function(cb)
    git.unstage_async({}, { dir = r }, cb)
  end)
  H.eq(res.ok, false, "unstage: refuses an empty list")

  -- ── discard_async ────────────────────────────────────────────────────────
  -- reset the playground: everything committed, then one staged and one unstaged change on a.txt
  F.commit(r, "second")
  F.write(r .. "/a.txt", "staged\n")
  F.git(r, { "add", "a.txt" })
  F.write(r .. "/a.txt", "unstaged\n")

  res = await(function(cb)
    git.discard_async({ "a.txt" }, { dir = r }, cb)
  end)
  H.eq(res.ok, true, "discard: the unstaged change is thrown away")
  H.eq(read(r .. "/a.txt"), "staged\n", "discard: the work tree is back at the index, not at HEAD")
  H.eq(status(r), "M  a.txt", "discard: the staged change stays")

  F.write(r .. "/a.txt", "unstaged again\n")
  res = await(function(cb)
    git.discard_async({ "a.txt" }, { dir = r, staged = true }, cb)
  end)
  H.eq(res.ok, true, "discard staged: staged and unstaged changes are thrown away")
  H.eq(read(r .. "/a.txt"), "two\n", "discard staged: the file is back at HEAD")
  H.eq(status(r), "", "discard staged: nothing left to commit")

  F.write(r .. "/added.txt", "added\n")
  F.git(r, { "add", "added.txt" })
  res = await(function(cb)
    git.discard_async({ "added.txt" }, { dir = r, staged = true }, cb)
  end)
  H.eq(res.ok, true, "discard staged: a newly added file can be discarded")
  H.eq(read(r .. "/added.txt"), nil, "discard staged: a newly added file is deleted (documented)")
  H.eq(status(r), "", "discard staged: and it is out of the index")

  F.write(r .. "/u.txt", "u\n")
  F.write(r .. "/ud/x.txt", "nested\n")
  F.write(r .. "/keep.txt", "keep\n")
  res = await(function(cb)
    git.discard_async({ "u.txt", "ud" }, { dir = r, untracked = true }, cb)
  end)
  H.eq(res.ok, true, "discard untracked: untracked files and directories are deleted")
  H.eq(read(r .. "/u.txt"), nil, "discard untracked: the file is gone")
  H.eq(vim.fn.isdirectory(r .. "/ud"), 0, "discard untracked: the directory is gone")
  H.eq(status(r), "?? keep.txt", "discard untracked: an untracked file not named stays")

  res = await(function(cb)
    git.discard_async({ "keep.txt" }, { dir = r }, cb)
  end)
  H.eq(res.ok, false, "discard: an untracked path without `untracked` fails")
  H.ok(
    type(res.err) == "string" and res.err:find("did not match", 1, true) ~= nil,
    ("discard: git's own pathspec message, got %s"):format(vim.inspect(res.err))
  )
  H.eq(read(r .. "/keep.txt"), "keep\n", "discard: the failed call deleted nothing")

  res = await(function(cb)
    git.discard_async({ "keep.txt" }, { dir = r, untracked = true, staged = true }, cb)
  end)
  H.eq(res.ok, false, "discard: `untracked` together with `staged` is refused")
  H.eq(read(r .. "/keep.txt"), "keep\n", "discard: the refused call deleted nothing")
  os.remove(r .. "/keep.txt")

  -- ── commit_async ─────────────────────────────────────────────────────────
  local function head_count()
    return tonumber((F.git(r, { "rev-list", "--count", "HEAD" })))
  end
  local function head_message()
    return (F.git(r, { "log", "-1", "--format=%B" }))
  end

  local before = head_count()
  F.write(r .. "/a.txt", "three\n")
  F.git(r, { "add", "a.txt" })
  local msg = '-starts with a dash and has "quotes" and $(no shell)\n\nbody line'
  res = await(function(cb)
    git.commit_async(msg, { dir = r }, cb)
  end)
  H.eq(res.ok, true, "commit: the staged change is committed")
  H.eq(head_count(), before + 1, "commit: one new commit")
  H.eq(head_message(), msg, "commit: the message arrives verbatim, no shell, no option parsing")
  H.ok(
    type(res.out) == "string" and res.out:find("starts with a dash", 1, true) ~= nil,
    ("commit: `out` is git's summary line, got %s"):format(vim.inspect(res.out))
  )
  H.eq(status(r), "", "commit: nothing left staged")

  res = await(function(cb)
    git.commit_async("nothing here", { dir = r }, cb)
  end)
  H.eq(res.ok, false, "commit: nothing staged fails")
  H.ok(
    type(res.err) == "string" and res.err:find("nothing to commit", 1, true) ~= nil,
    ("commit: git's own stdout reason, not 'exit code 1', got %s"):format(vim.inspect(res.err))
  )

  local sync
  res, sync = await(function(cb)
    git.commit_async("  \n ", { dir = r }, cb)
  end)
  H.eq(res.ok, false, "commit: a blank message is refused")
  H.eq(sync, false, "commit: the refusal is scheduled")
  H.eq(head_count(), before + 1, "commit: the refused call made no commit")

  res = await(function(cb)
    git.commit_async("reworded", { dir = r, amend = true }, cb)
  end)
  H.eq(res.ok, true, "commit amend: rewording the last commit succeeds")
  H.eq(head_count(), before + 1, "commit amend: no new commit")
  H.eq(head_message(), "reworded", "commit amend: the new message replaced the old one")

  F.write(r .. "/a.txt", "four\n")
  F.git(r, { "add", "a.txt" })
  res = await(function(cb)
    git.commit_async(nil, { dir = r, amend = true, no_edit = true }, cb)
  end)
  H.eq(res.ok, true, "commit amend no_edit: succeeds")
  H.eq(head_message(), "reworded", "commit amend no_edit: the message is kept")
  H.eq(F.git(r, { "show", "HEAD:a.txt" }), "four", "commit amend no_edit: the content changed")

  res = await(function(cb)
    git.commit_async(nil, { dir = r, no_edit = true }, cb)
  end)
  H.eq(res.ok, false, "commit: `no_edit` without `amend` is refused")

  res = await(function(cb)
    -- the wrong type is the point under test
    ---@diagnostic disable-next-line: assign-type-mismatch
    git.commit_async("x", { dir = r, cleanup = "bogus" }, cb)
  end)
  H.eq(res.ok, false, "commit: an unknown cleanup mode is refused")

  F.write(r .. "/a.txt", "five\n")
  F.git(r, { "add", "a.txt" })
  res = await(function(cb)
    git.commit_async("subject\n# a comment line\nkept", { dir = r, cleanup = "strip" }, cb)
  end)
  H.eq(res.ok, true, "commit cleanup=strip: succeeds")
  H.eq(head_message(), "subject\nkept", "commit cleanup=strip: the comment line is gone")

  -- a refusing hook is the failure, its output the reason
  local hook = r .. "/.git/hooks/commit-msg"
  F.write(hook, "#!/bin/sh\necho 'hook says no' >&2\nexit 1\n")
  vim.fn.setfperm(hook, "rwxr-xr-x")
  F.write(r .. "/a.txt", "six\n")
  F.git(r, { "add", "a.txt" })
  local count = head_count()
  res = await(function(cb)
    git.commit_async("blocked", { dir = r }, cb)
  end)
  H.eq(res.ok, false, "commit: a refusing commit-msg hook fails the commit")
  H.ok(
    type(res.err) == "string" and res.err:find("hook says no", 1, true) ~= nil,
    ("commit: the hook's own output is the reason, got %s"):format(vim.inspect(res.err))
  )
  H.eq(head_count(), count, "commit: the blocked commit was not made")
  os.remove(hook)
end

return function(H)
  local ok, err = pcall(run, H)
  if F_ref then
    F_ref.cleanup()
    F_ref = nil
  end
  if not ok then
    error(err, 0)
  end
end
