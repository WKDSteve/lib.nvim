-- TESTS/git_safe_spec.lua — lib.nvim.git.safe: a repository that names programs in its own configuration
--
-- Real repositories whose configuration names a program for every setting git starts one for. Each program only leaves
-- a file named after itself in the temporary folder. What a call of lib.nvim.git ran is read off these files.

return function(H)
  local git = require("lib.nvim.git")
  local safe = require("lib.nvim.git.safe")
  local dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
  local F = dofile(dir .. "git_fixture.lua")(H)

  -- ── the arguments, without a repository ─────────────────────────────────
  local plain = F.tmpdir("-plain")
  local function args_of(args, call)
    call = vim.tbl_extend("keep", call or {}, { dir = plain })
    return table.concat(safe.args(safe.purpose(args, call), args, call), " ")
  end
  H.eq(args_of({ "commit", "-m", "x" }), "commit -m x", "act: the arguments stay as they are")
  H.eq(args_of({ "fetch" }), "fetch", "a fetch is the user's, unless the repository is untrusted")
  H.ok(args_of({ "fetch" }, { untrusted = true }):find("gc.auto=0", 1, true), "... then it is not")
  H.eq(args_of({ "reflog", "expire" }), "reflog expire", "reflog expire is no reading call")
  H.ok(args_of({ "reflog", "-1" }):find("core.fsmonitor=false", 1, true), "reflog -1 is one")
  H.ok(
    args_of({ "stash", "list" }, { read_only = true }):find("core.fsmonitor=false", 1, true),
    "read_only makes any verb a reading call"
  )
  H.eq(
    args_of({ "config", "--get", "core.fsmonitor" }, { read_only = true }),
    "config --get core.fsmonitor",
    "a verb that reports the configuration is not answered by our own switches"
  )
  H.eq(
    args_of({ "rev-parse", "--git-path", "hooks" }):find("hooksPath", 1, true),
    nil,
    "... nor is rev-parse --git-path"
  )
  H.ok(
    args_of({ "-c", "a.b=show", "-C", ".", "log", "-1" }, { untrusted = true }):find(
      "log --ignore-submodules=dirty --no-ext-diff --no-textconv -1",
      1,
      true
    ),
    "the options stand behind the verb, whatever is in front of it"
  )

  if vim.fn.has("win32") == 1 then -- the programs below are shell scripts
    F.cleanup()
    return
  end

  -- ── the hostile repository ──────────────────────────────────────────────
  local box = F.tmpdir("-box")
  local marks = box .. "/marks"
  vim.fn.mkdir(marks, "p")
  local function program(name, body)
    local path = box .. "/" .. name
    F.write(path, ('#!/bin/sh\necho x > "%s/%s"\n%s\n'):format(marks, name, body or "exit 1"))
    vim.uv.fs_chmod(path, 493) -- 0755
    return path
  end
  --- The programs that ran since the last call.
  local function ran()
    local list = {}
    for name in vim.fs.dir(marks) do
      list[#list + 1] = name
    end
    for _, name in ipairs(list) do
      vim.fn.delete(marks .. "/" .. name)
    end
    table.sort(list)
    return table.concat(list, " ")
  end
  local function await(start)
    local got
    start(function(...)
      got = { n = select("#", ...), ... }
    end)
    vim.wait(20000, function()
      return got ~= nil
    end, 5)
    H.ok(got ~= nil, "an answer arrived")
    return unpack(got, 1, got.n)
  end

  --- A repository with two commits, the second one signed.
  local function make(suffix)
    local repo = F.init(suffix)
    F.write(repo .. "/a.txt", "one\n")
    local parent = F.commit(repo, "one\n")
    F.write(repo .. "/a.txt", "two\n")
    F.git(repo, { "add", "-A" })
    F.write(
      box .. "/object",
      table.concat({
        "tree " .. F.git(repo, { "write-tree" }),
        "parent " .. parent,
        "author t <t@e.invalid> 1700000000 +0000",
        "committer t <t@e.invalid> 1700000000 +0000",
        "gpgsig -----BEGIN PGP SIGNATURE-----",
        " ",
        " none",
        " -----END PGP SIGNATURE-----",
        "",
        "signed",
        "",
      }, "\n")
    )
    local signed = F.git(repo, { "hash-object", "-t", "commit", "-w", box .. "/object" })
    F.git(repo, { "reset", "-q", "--hard", signed })
    return repo
  end

  local SETTINGS = {
    ["core.fsmonitor"] = program("fsmonitor"),
    ["diff.spec.textconv"] = program("textconv", 'cat "$1"'),
    ["diff.spec.command"] = program("diff-driver", "exit 0"),
    ["diff.external"] = program("diff-external", "exit 0"),
    ["gpg.program"] = program("gpg"),
    ["core.pager"] = program("pager", "cat"),
    ["log.showSignature"] = "true",
  }
  local HOOKS = { "post-index-change", "reference-transaction", "post-checkout", "pre-commit" }
  local function arm(repo)
    F.write(repo .. "/.git/info/attributes", "*.txt diff=spec\n")
    for key, value in pairs(SETTINGS) do
      F.git(repo, { "config", key, value })
    end
    F.git(repo, { "config", "user.name", "t" })
    F.git(repo, { "config", "user.email", "t@e.invalid" })
    for _, hook in ipairs(HOOKS) do
      vim.fn.mkdir(repo .. "/.git/hooks", "p")
      vim.uv.fs_symlink(program("hook-" .. hook, "exit 0"), repo .. "/.git/hooks/" .. hook)
    end
    ran()
  end
  --- Give the file another time stamp, so that git looks at it again.
  local stamp = 1600000000
  local function touch(repo)
    stamp = stamp + 1000
    vim.uv.fs_utime(repo .. "/a.txt", stamp, stamp)
  end

  local origin = make("-origin")
  local repo = make("-repo")
  F.git(repo, { "remote", "add", "origin", origin })
  F.git(repo, { "fetch", "-q", "origin" })
  F.git(repo, { "branch", "-q", "side" })
  F.git(repo, { "branch", "-q", "--set-upstream-to=origin/main", "main" })
  arm(repo)
  -- the repository is armed at all: without our switches git runs the programs
  F.git(repo, { "status" })
  F.git(repo, { "log", "-1", "-p" })
  F.git(repo, { "diff", "HEAD~1" })
  F.git(repo, { "blame", "a.txt" })
  local armed = ran()
  for _, name in ipairs({ "fsmonitor", "textconv", "diff-driver", "gpg", "post-index-change" }) do
    H.ok(armed:find(name, 1, true) ~= nil, "armed: plain git runs " .. name .. ": " .. armed)
  end

  -- ── every public function ───────────────────────────────────────────────
  local o = { dir = repo }
  local function sync(name, ...)
    local call = { ... }
    return function()
      return git[name](unpack(call))
    end
  end
  local function async(name, ...)
    local call = { ... }
    return function()
      return await(function(done)
        call[#call + 1] = done
        return git[name](unpack(call))
      end)
    end
  end
  local READS = {
    in_git_repo = sync("in_git_repo", o),
    repo_root = sync("repo_root", o),
    current_branch = sync("current_branch", o),
    is_detached_head = sync("is_detached_head", o),
    is_dirty = sync("is_dirty", o),
    is_tracked = sync("is_tracked", "a.txt", o),
    upstream = sync("upstream", o),
    ahead_behind = sync("ahead_behind", o),
    head_hash = sync("head_hash", o),
    tree_hash = sync("tree_hash", o),
    head_short_hash = sync("head_short_hash", o),
    describe = sync("describe", o),
    info = sync("info", repo),
    refs = sync("refs", repo),
    refs_async = async("refs_async", repo, {}),
    status_porcelain = sync("status_porcelain", o),
    status_porcelain_async = async("status_porcelain_async", o),
    remote_url = sync("remote_url", "origin", o),
    remote_url_fast = sync("remote_url_fast", "origin", o),
    relative_path = sync("relative_path", "a.txt", o),
    current_ref = sync("current_ref", repo),
    current_ref_fast = sync("current_ref_fast", repo),
    head_hash_fast = sync("head_hash_fast", o),
    ahead_behind_fast = sync("ahead_behind_fast", o),
    show = sync("show", "", "a.txt", o),
    show_async = async("show_async", "HEAD", "a.txt", o),
    is_skip_worktree = sync("is_skip_worktree", "a.txt", o),
    log = sync("log", nil, { dir = repo, name_status = true }),
    log_async = async("log_async", nil, o),
    rev_parse = sync("rev_parse", "HEAD", o),
    rev_parse_async = async("rev_parse_async", "HEAD", o),
    merge_base = sync("merge_base", "HEAD", "HEAD~1", o),
    merge_base_async = async("merge_base_async", "HEAD", "HEAD~1", o),
    is_ancestor = sync("is_ancestor", "HEAD~1", "HEAD", o),
    is_ancestor_async = async("is_ancestor_async", "HEAD~1", "HEAD", o),
    tags = sync("tags", o),
    tags_async = async("tags_async", o),
    blame_porcelain = sync("blame_porcelain", "a.txt", o),
    blame_porcelain_async = async("blame_porcelain_async", "a.txt", o),
  }
  -- What changes something, or starts no git. `run`/`run_async` have their own cases below.
  local OTHERS = {
    "checkout",
    "clear_line_diff",
    "commit_async",
    "discard_async",
    "fetch_async",
    "parse_log",
    "parse_status",
    "pull_async",
    "push_async",
    "run",
    "run_async",
    "session_env",
    "set_skip_worktree",
    "stage_async",
    "toggle_skip_worktree",
    "unstage_async",
    "update_async",
  }
  for name, value in pairs(git) do
    if type(value) == "function" then
      H.ok(
        (READS[name] ~= nil) ~= vim.tbl_contains(OTHERS, name),
        ("lib.nvim.git.%s is new: add it to READS, or to OTHERS when it is no reading call"):format(
          name
        )
      )
    end
  end
  for name, call in vim.spairs(READS) do
    touch(repo)
    local value = call()
    H.eq(ran(), "", name .. ": no program of the repository ran")
    H.ok(value ~= nil, name .. ": ... and it answered")
  end

  -- ── run: the verbs a plugin hands over ──────────────────────────────────
  for _, args in ipairs({
    { "status", "--short" },
    { "diff" },
    { "diff", "HEAD~1" },
    { "--no-optional-locks", "diff", "--cached", "HEAD~1" },
    { "log", "-1", "-p" },
    { "show", "HEAD" },
    { "blame", "a.txt" },
    { "ls-files", "-m" },
    { "diff-tree", "-p", "HEAD" },
    { "grep", "two" },
    { "describe", "--always", "--dirty" },
    { "reflog", "show", "-p", "-1" },
  }) do
    for _, read_only in ipairs({ false, true }) do
      touch(repo)
      local what = ("run %s (read_only = %s)"):format(table.concat(args, " "), tostring(read_only))
      local res = git.run(args, { dir = repo, read_only = read_only })
      H.ok(res.ok, what .. ": works: " .. tostring(res.stderr))
      H.eq(ran(), "", what .. ": no program of the repository ran")
    end
  end
  local shown = git.run({ "diff", "HEAD~1" }, o).stdout
  H.ok(shown:find("+two", 1, true) ~= nil, "run diff: git's own diff is what is shown")
  git.run({ "log", "-1", "-p", "--textconv" }, o)
  H.eq(ran(), "textconv", "run: an option the caller passes itself wins")

  -- ── where the setting stands ────────────────────────────────────────────
  local tool = program("placed", 'cat "$1"')
  local setting = ('[diff "spec"]\n\ttextconv = "%s"\n'):format(tool)
  local attributes = "*.txt diff=spec\n"
  local function placed(where, what)
    local res = git.run({ "log", "-1", "-p" }, { dir = where })
    H.ok(res.ok, what .. ": works: " .. tostring(res.stderr))
    H.eq(ran(), "", what .. ": found")
  end
  local function fresh(suffix)
    local r = make(suffix)
    F.write(r .. "/.git/info/attributes", attributes)
    return r
  end
  local function append(path, text)
    local f = assert(io.open(path, "ab"))
    f:write(text)
    f:close()
  end

  local r = fresh("-below")
  append(r .. "/.git/config", setting)
  vim.fn.mkdir(r .. "/sub/deep", "p")
  placed(r .. "/sub/deep", "a folder below the root")
  F.write(r .. "/sub/.git/HEAD", "ref: refs/heads/none\n")
  placed(r .. "/sub/deep", "an invalid .git in between, which git skips")
  vim.uv.fs_symlink(r .. "/sub/deep", box .. "/link")
  placed(box .. "/link", "a symbolic link into the repository")
  F.git(r, { "worktree", "add", "-q", box .. "/linked", "HEAD" })
  ran()
  placed(box .. "/linked", "a linked worktree")
  local bare = F.tmpdir("-bare")
  F.git(r, { "clone", "-q", "--bare", r, bare .. "/r.git" })
  F.write(bare .. "/r.git/info/attributes", attributes)
  append(bare .. "/r.git/config", setting)
  ran()
  placed(bare .. "/r.git", "a bare repository")

  r = fresh("-worktree-config")
  F.git(r, { "config", "extensions.worktreeConfig", "true" })
  F.write(r .. "/.git/config.worktree", setting)
  placed(r, "config.worktree")

  r = fresh("-include")
  F.write(r .. "/.git/more", "[include]\n\tpath = most\n")
  F.write(r .. "/.git/most", setting:upper():gsub("TEXTCONV = .*", 'TextConv="' .. tool .. '"\n'))
  F.write(r .. "/.git/info/attributes", "*.txt diff=SPEC\n")
  append(r .. "/.git/config", '[includeIf "gitdir:**"]\n\tpath = "more"\n')
  placed(r, "an included file of an included file")

  r = fresh("-env")
  append(r .. "/.git/config", setting)
  local res = git.run({ "log", "-1", "-p" }, { dir = plain, env = { GIT_DIR = r .. "/.git" } })
  H.ok(res.ok, "GIT_DIR: works: " .. tostring(res.stderr))
  H.eq(ran(), "", "GIT_DIR of the call: found")
  res = git.run({ "--git-dir", r .. "/.git", "log", "-1", "-p" }, { dir = plain })
  H.ok(res.ok, "--git-dir: works: " .. tostring(res.stderr))
  H.eq(ran(), "", "--git-dir: found")
  H.eq(safe.repo_config(r .. "/nowhere").unsure, true, "a folder that is not there: unsure")
  append(r .. "/.git/config", "[include]\n\tpath = /dev/zero\n")
  H.eq(safe.repo_config(r).unsure, true, "an include that is no file is not read")

  -- Whatever git reports as set in the repository, `names` sees too. More is allowed, less is not.
  do
    local bad = "gitdir:" .. box -- a condition that holds nowhere
    local forms = {
      { "behind the header", '[remote "o"] promisor = true\n' },
      { "right behind the header", '[remote "o"]promisor=true\n' },
      { "no value", '[remote "o"]\n\tpromisor\n' },
      { "no value, behind the header", '[remote "o"] promisor\n' },
      { "no value, blanks", "[log]\n\tshowSignature \t\n" },
      { "no value, CR LF", '[remote "o"]\r\n\tpromisor\r\n[log]\r\nshowSignature\r\n' },
      { "no value, at the end of the file", "[log]\nshowSignature" },
      { "a byte order mark", "\239\187\191[log]\nshowSignature\n" },
      { "blanks around the =", '[diff "x"]\n  TextConv \t =  cat\n' },
      { "a comment behind the value", '[diff "x"]\n\tcommand = cat # not = this\n;external = x\n' },
      { "a value that goes on", "[core]\n\tsshCommand = ssh \\\n\t-v\n\taskPass = x\\\n" },
      { "a value that hides a key", '[a]\n\tb = "x;"\\\n y\n[diff]\n\texternal = x\n' },
      { "the old section form", "[remote.O]\n\tpromisor\n[credential.X]\nhelper = x\n" },
      { "a section with escapes", '[remote "a\\"]b\\\\"]\n\tuploadPack = x\n\tvcs = y\n' },
      { "an empty value", "[core]\n\tgitProxy =\n\tfsmonitor = \n" },
      { "several on one page", "[fetch]\nbundleURI=x\n\n\n[core]\n\n\talternateRefsCommand=y" },
      { "an include", "[include]\n\tpath = more\n" },
      { "an include in quotes", '[include]\n\tpath = "with blank"\n' },
      { "an include in half quotes", '[include]\n\tpath = with" "blank\n' },
      { "an include that goes on", "[include]\n\tpath = mo\\\nre\n" },
      { "an include with a comment", "[include]\n\tpath = more # here\n" },
      { "an include with an escape", '[include]\n\tpath = "a\\\\b"\n' },
      { "an include with a tab", "[include]\n\tpath = with\tblank\n" },
      { "an include behind the header", '[includeIf "gitdir:**"] path=more\n' },
      { "a condition that does not hold", ('[includeIf "%s"]\npath = more\n'):format(bad) },
      { "an include from the home folder", "[include]\n\tpath = ~/more\n" },
      { "an include that is not there", "[include]\n\tpath = none\n[log]\nshowSignature\n" },
      { "config.worktree", "", "[remote.w]\n\tpromisor\n" },
      { "config.worktree with an include", "", "[include]\n\tpath = more\n" },
    }
    local home = vim.env.HOME
    local read, seen = 0, 0
    for _, form in ipairs(forms) do
      local c = F.init("-form")
      F.git(c, { "config", "extensions.worktreeConfig", form[3] and "true" or "false" })
      for _, name in ipairs({ "more", "with blank", "a\\b" }) do
        F.write(c .. "/.git/" .. name, "[credential]\n\thelper = x\n[log] showSignature\n")
      end
      if form[2]:sub(1, 1) == "\239" then -- only at the start of a file
        local fd = assert(io.open(c .. "/.git/config", "rb"))
        local old = fd:read("*a")
        fd:close()
        F.write(c .. "/.git/config", form[2] .. old)
      else
        append(c .. "/.git/config", form[2])
      end
      if form[3] then
        F.write(c .. "/.git/config.worktree", form[3])
      end
      vim.env.HOME = c .. "/.git"
      local listed = vim
        .system({ "git", "-C", c, "config", "--list", "--show-scope", "--name-only", "-z" })
        :wait()
      local cfg = safe.repo_config(c)
      vim.env.HOME = home
      H.eq(listed.code, 0, form[1] .. ": git reads it: " .. tostring(listed.stderr))
      read = read + 1
      for scope, key in listed.stdout:gmatch("(%Z*)%z(%Z*)%z") do
        if scope == "local" or scope == "worktree" then
          seen = seen + 1
          H.ok(
            safe.names(cfg, key:match("[^.]*$"):lower()),
            ("%s: git has %s, safe does not see it"):format(form[1], key)
          )
        end
      end
    end
    H.eq(read, #forms, "forms: all of them were compared")
    H.ok(seen > 5 * #forms, "forms: ... with keys to compare: " .. seen)
    local none = F.init("-form-none")
    H.eq(
      safe.names(safe.repo_config(none), "promisor"),
      false,
      "forms: a plain repository has none"
    )
  end

  -- a name with a blank at its end is another folder
  r = fresh("-blank")
  append(r .. "/.git/config", setting)
  vim.uv.fs_rename(r .. "/.git", r .. "/real ")
  F.write(r .. "/.git", "gitdir: real \n")
  placed(r, "a .git file whose target ends in a blank")

  -- a submodule with a configuration of its own, not even named in .gitmodules
  local outer = make("-outer")
  F.git(outer, { "clone", "-q", origin, outer .. "/inner" })
  F.git(outer, { "add", "inner" })
  arm(outer .. "/inner")
  touch(outer .. "/inner")
  H.ok(git.status_porcelain({ dir = outer }) ~= nil, "submodule: status answers")
  H.eq(ran(), "", "submodule: its programs do not run either")
  F.write(outer .. "/inner/a.txt", "three\n")
  F.git(outer .. "/inner", { "-c", "core.fsmonitor=false", "commit", "-q", "-a", "-m", "three" })
  F.git(outer, { "config", "diff.submodule", "diff" })
  ran()
  local inner = git.run({ "diff" }, { dir = outer })
  H.ok(inner.stdout:find("Submodule inner", 1, true) ~= nil, "submodule: its commits are listed")
  H.eq(ran(), "", "submodule: a diff that would run inside it does not")
  F.git(outer, { "config", "--unset", "diff.submodule" })

  -- ── the filters of an untrusted repository ──────────────────────────────
  local filter = program("filter", "cat")
  local broken = program("filter-process")
  for _, case in ipairs({
    { "spec", '[filter "spec"]\n\tclean = %s\n\tsmudge = %s\n' },
    { "spec", '[filter "spec"]\n\tprocess = ' .. broken .. "\n\trequired\n\tclean = %s\n" },
    { "Spec", '[Filter "Spec"] clean = %s\n' },
    { "old", "[filter.OLD]\n\tclean = %s\n" },
    { "a.b\\c", '[filter "a.b\\\\c"]\n\tclean = %s\n' },
    { 'q"q', '[filter "q\\"q"]\n\tclean = %s\n' },
    { "a=b", '[filter "a=b"]\n\tclean = %s\n', "refused" },
  }) do
    local name, text, special = case[1], case[2], case[3]
    local f = make("-filter")
    F.write(f .. "/.git/info/attributes", ("*.txt filter=%s\n"):format(name))
    append(f .. "/.git/config", text:format(filter, filter))
    for _, args in ipairs({
      { "status", "--porcelain" },
      { "diff" },
      { "blame", "a.txt" },
      { "ls-files", "-m" },
    }) do
      local what = ("untrusted, filter %s, %s"):format(name, args[1])
      touch(f)
      git.run(args, { dir = f })
      H.ok(ran():find("filter", 1, true) ~= nil, what .. ": it runs in a trusted one")
      touch(f)
      local out = git.run(args, { dir = f, untrusted = true })
      H.eq(ran(), "", what .. ": it does not run")
      H.eq(out.ok, special ~= "refused", what .. ": the outcome: " .. tostring(out.stderr))
    end
    H.eq(
      git.run({ "log", "-1" }, { dir = f, untrusted = true }).ok,
      true,
      "untrusted, filter " .. name .. ": log needs none and works"
    )
  end
  F.git(outer .. "/inner", { "config", "filter.spec.clean", filter })
  F.write(outer .. "/inner/.git/info/attributes", "*.txt filter=spec\n")
  for _, args in ipairs({
    { "status", "--porcelain" },
    { "diff" },
    { "describe", "--always", "--dirty" },
  }) do
    touch(outer .. "/inner")
    H.ok(git.run(args, { dir = outer, untrusted = true }).ok, "untrusted, submodule: works")
    H.eq(ran(), "", "untrusted, submodule: no filter runs for " .. args[1])
  end
  F.git(outer .. "/inner", { "config", "--unset", "filter.spec.clean" })
  r = fresh("-unread")
  append(r .. "/.git/config", "[include]\n\tpath = ~nobody/x\n")
  H.eq(
    git.run({ "status" }, { dir = r, untrusted = true }).ok,
    false,
    "untrusted: a configuration that cannot be read is refused where a filter could run"
  )

  -- ── the user's own configuration stays in force ─────────────────────────
  local before = vim.env.GIT_CONFIG_GLOBAL
  vim.env.GIT_CONFIG_GLOBAL = box .. "/gitconfig"
  F.write(box .. "/gitconfig", "[diff]\n\tsubmodule = diff\n")
  git.run({ "diff" }, { dir = outer })
  H.eq(ran(), "", "global: diff.submodule of the user does not run the programs of a submodule")
  F.write(box .. "/gitconfig", setting .. "[log]\n\tshowSignature = true\n")
  r = fresh("-global")
  git.run({ "log", "-1", "-p" }, { dir = r })
  H.eq(ran(), "placed", "global: a textconv of the user runs as before")
  git.run({ "log", "-1", "-p" }, { dir = r, untrusted = true })
  H.eq(ran(), "", "global: ... but not for an untrusted repository")
  F.git(r, { "config", "gpg.program", SETTINGS["gpg.program"] })
  git.run({ "log", "-1", "--format=%h" }, { dir = r })
  H.eq(
    ran(),
    "",
    "global: showSignature of the user does not start the gpg.program of the repository"
  )
  vim.env.GIT_CONFIG_GLOBAL = before

  -- ── core.fsmonitor=true is git's own daemon ─────────────────────────────
  r = fresh("-daemon")
  local function pinned()
    local value
    local real = vim.system
    H.with_patched(vim, "system", function(cmd, ...)
      for _, arg in ipairs(cmd) do
        value = value or arg:match("^core%.fsmonitor=(.*)$")
      end
      return real(cmd, ...)
    end, function()
      git.is_dirty({ dir = r })
    end)
    return value
  end
  F.git(r, { "config", "core.fsmonitor", "true" })
  H.eq(pinned(), "false", "fsmonitor: off where the daemon never ran")
  vim.fn.mkdir(r .. "/.git/fsmonitor--daemon", "p")
  pinned() -- asks git in the background
  H.ok(
    vim.wait(10000, function()
      return pinned() == "true"
    end, 20),
    "fsmonitor: the daemon stays on where it is on"
  )
  r = fresh("-no-daemon")
  F.git(r, { "config", "core.fsmonitor", SETTINGS["core.fsmonitor"] })
  vim.fn.mkdir(r .. "/.git/fsmonitor--daemon", "p")
  for _ = 1, 5 do
    H.eq(pinned(), "false", "fsmonitor: a program is never taken for the daemon")
    vim.wait(30)
  end
  H.eq(ran(), "", "fsmonitor: ... nor run")

  -- ── a missing object of a partial clone ─────────────────────────────────
  F.git(origin, { "config", "uploadpack.allowFilter", "true" })
  for key, value in pairs({
    ["core.sshCommand"] = "ssh://git@example.invalid/r.git",
    ["remote.origin.uploadpack"] = false,
    ["protocol.ext.allow"] = "ext::" .. program("lazy"),
  }) do
    local partial = F.tmpdir("-partial")
    F.git(partial, {
      "clone",
      "-q",
      "--filter=blob:none",
      "--no-checkout",
      "file://" .. origin,
      partial .. "/r",
    })
    partial = partial .. "/r"
    F.git(partial, { "config", key, key:find("allow") and "always" or program("lazy") })
    -- as git also reads it: no value is true
    F.git(partial, { "config", "--unset", "remote.origin.promisor" })
    F.git(partial, { "config", "--unset", "extensions.partialClone" }, { allow_fail = true })
    append(partial .. "/.git/config", '[remote "origin"]\n\tpromisor\n')
    if value then
      F.git(partial, { "remote", "set-url", "origin", value })
    end
    ran()
    H.eq(git.show("HEAD", "a.txt", { dir = partial }), nil, key .. ": the object stays missing")
    H.eq(ran(), "", key .. ": ... and nothing was started to fetch it")
  end
  local partial = F.tmpdir("-partial-plain")
  F.git(partial, {
    "clone",
    "-q",
    "--filter=blob:none",
    "--no-checkout",
    "file://" .. origin,
    partial .. "/r",
  })
  H.eq(
    git.show("HEAD", "a.txt", { dir = partial .. "/r" }),
    "two\n",
    "a partial clone that names no program fetches the object as before"
  )

  -- ── what the user asked for keeps the repository's settings ─────────────
  r = make("-act")
  F.git(r, { "remote", "add", "origin", origin })
  F.git(r, { "branch", "-q", "side" })
  arm(r)
  H.eq(git.checkout("side", { dir = r }), true, "checkout works")
  H.ok(ran():find("hook-post-checkout", 1, true) ~= nil, "checkout: the hook ran")
  F.write(r .. "/a.txt", "three\n")
  await(function(done)
    git.stage_async({ "a.txt" }, { dir = r }, done)
  end)
  local ok, err = await(function(done)
    git.commit_async("three", { dir = r }, done)
  end)
  H.eq(ok, true, "commit works: " .. tostring(err))
  H.ok(ran():find("hook-pre-commit", 1, true) ~= nil, "commit: the hook ran")

  -- ── fetch: the user's, and in an untrusted repository ───────────────────
  F.write(origin .. "/b.txt", "b\n")
  F.commit(origin, "more\n")
  ok, err = await(function(done)
    git.fetch_async({ dir = r, untrusted = true }, done)
  end)
  H.eq(ok, true, "untrusted fetch: works: " .. tostring(err))
  H.eq(ran(), "", "untrusted fetch: no hook ran")
  F.write(origin .. "/c.txt", "c\n")
  F.commit(origin, "even more\n")
  local changed
  ok, err, changed = await(function(done)
    git.fetch_async({ dir = r }, done)
  end)
  H.eq(ok, true, "fetch: works: " .. tostring(err))
  H.eq(changed, true, "fetch: moved a ref")
  H.ok(ran():find("hook-reference-transaction", 1, true) ~= nil, "fetch: the hook ran")
  F.git(r, { "config", "core.sshCommand", program("ssh") })
  F.git(r, { "remote", "set-url", "origin", "ssh://git@example.invalid/r.git" })
  ran()
  ok, err = await(function(done)
    git.fetch_async({ dir = r, untrusted = true }, done)
  end)
  H.eq(ok, false, "untrusted fetch: refused where the repository names a program")
  H.ok(
    tostring(err):find("core.sshcommand", 1, true) ~= nil,
    "... which is named: " .. tostring(err)
  )
  H.eq(ran(), "", "... without running it")
  await(function(done)
    git.fetch_async({ dir = r }, done)
  end)
  H.ok(ran():find("ssh", 1, true) ~= nil, "fetch: the user's own one uses core.sshCommand")

  F.cleanup()
end
