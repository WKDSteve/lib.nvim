-- TESTS/git_commit_ref_spec.lua — lib.nvim.git.commit_ref: parse/token_at by
-- form, resolve_async against real temp repositories (bare hash, repo@hash,
-- unknown repo, missing and ambiguous commit, SSH and HTTPS remotes),
-- fetch_async and lines_async.

return function(H)
  local dir0 = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
  local F = dofile(dir0 .. "git_fixture.lua")(H)
  local ref = require("lib.nvim.git.commit_ref")

  local function same(got, want, msg)
    H.ok(vim.deep_equal(got, want), msg .. " (got " .. vim.inspect(got) .. ")")
  end

  ---@param fn fun(done: fun(...))
  local function await(fn)
    local out, finished = nil, false
    fn(function(...)
      out, finished = { n = select("#", ...), ... }, true
    end)
    vim.wait(10000, function()
      return finished
    end, 10)
    H.ok(finished, "await: the callback ran")
    return unpack(out or {}, 1, out and out.n or 0)
  end

  -- ── parse: the form only ─────────────────────────────────────────────────
  same(ref.parse("a02ddae"), { sha = "a02ddae" }, "parse: a bare short hash")
  local full = "0123456789abcdef0123456789abcdef01234567"
  same(ref.parse(full), { sha = full }, "parse: a full hash")
  H.eq(ref.parse("deadbeef"), nil, "parse: a hex WORD (no digit) is not a hash")
  H.eq(ref.parse("1234567"), nil, "parse: digits only is a number, not a hash")
  H.eq(ref.parse("a02dda"), nil, "parse: 6 characters are too short")
  H.eq(ref.parse(full .. "a"), nil, "parse: 41 characters are too long")
  H.eq(ref.parse("feature"), nil, "parse: an ordinary word")
  same(
    ref.parse("tasks.nvim@a02ddae"),
    { repo = "tasks.nvim", sha = "a02ddae" },
    "parse: repo@hash"
  )
  same(
    ref.parse("lib.nvim@1234567"),
    { repo = "lib.nvim", sha = "1234567" },
    "parse: behind repo@ an all-digit hash is explicit enough"
  )
  same(
    ref.parse("lib.nvim@a02ddae..b13eeaf"),
    { repo = "lib.nvim", sha = "a02ddae", to = "b13eeaf" },
    "parse: repo@a..b is its first commit, `to` keeps the second"
  )
  H.eq(ref.parse("lib.nvim@zzzzzzz"), nil, "parse: repo@ with a non-hex tail")

  -- ── token_at: inside a line ──────────────────────────────────────────────
  local line = "fixed in tasks.nvim@a02ddae, see 9fceb02."
  local tok = ref.token_at(line, 15)
  H.eq(tok and tok.repo, "tasks.nvim", "token_at: the repo@ form under the cursor")
  H.eq(
    tok and line:sub(tok.first, tok.last),
    "tasks.nvim@a02ddae",
    "token_at: range excludes the comma"
  )
  tok = ref.token_at(line, 38)
  H.eq(tok and tok.sha, "9fceb02", "token_at: a bare hash before a full stop")
  H.eq(tok and line:sub(tok.first, tok.last), "9fceb02", "token_at: range excludes the full stop")
  H.eq(ref.token_at(line, 3), nil, "token_at: a plain word")
  H.eq(ref.token_at(line, #line + 5), nil, "token_at: past the end")

  -- ── resolve_async ────────────────────────────────────────────────────────
  local repos = F.tmpdir("-repos")
  local proj = repos .. "/proj.nvim"
  vim.fn.mkdir(proj, "p")
  F.git(proj, { "init", "-q", "-b", "main" })
  F.write(proj .. "/a.txt", "one\n")
  local sha1 = F.commit(proj, "first commit\n\nbody line\n")
  F.write(proj .. "/a.txt", "two\n")
  F.write(proj .. "/b.txt", "bee\n")
  local sha2 = F.commit(proj, "second commit\n")
  F.git(proj, { "remote", "add", "origin", "https://github.com/WKDSteve/proj.nvim.git" })

  local opts = { roots = { repos }, dir = proj }

  local r = await(function(done)
    ref.resolve_async({ sha = sha1:sub(1, 8) }, opts, done)
  end)
  H.eq(r.status, "local", "resolve: a bare hash resolves in the buffer's repo")
  H.eq(r.full, sha1, "resolve: ...to the full hash")
  H.eq(
    r.url,
    "https://github.com/WKDSteve/proj.nvim/commit/" .. sha1,
    "resolve: ...with the web URL from an https remote"
  )

  r = await(function(done)
    ref.resolve_async(
      { repo = "proj.nvim", sha = sha2:sub(1, 9) },
      { roots = { repos }, dir = repos },
      done
    )
  end)
  H.eq(r.status, "local", "resolve: repo@hash finds the repo by name, wherever the buffer is")
  H.eq(r.full, sha2, "resolve: repo@hash full hash")

  r = await(function(done)
    ref.resolve_async({ repo = "nope.nvim", sha = sha2:sub(1, 9) }, opts, done)
  end)
  H.eq(r.status, "no_repo", "resolve: an unknown repo")

  r = await(function(done)
    ref.resolve_async(
      { sha = sha2:sub(1, 9) },
      { roots = { repos }, dir = F.tmpdir("-plain") },
      done
    )
  end)
  H.ok(
    r.status == "no_repo" or r.status == "local" or r.status == "missing",
    "resolve: a dir outside any repo falls back to the cwd"
  )

  r = await(function(done)
    ref.resolve_async(
      { sha = "abcdef0123" },
      { roots = { repos }, dir = proj, cache = false },
      done
    )
  end)
  H.eq(r.status, "missing", "resolve: a hash the repo does not have")

  -- SSH remote and an unknown host
  F.git(proj, { "remote", "set-url", "origin", "git@gitlab.com:grp/sub/proj.nvim.git" })
  ref.clear_cache()
  r = await(function(done)
    ref.resolve_async({ sha = sha1:sub(1, 8) }, opts, done)
  end)
  H.eq(
    r.url,
    "https://gitlab.com/grp/sub/proj.nvim/-/commit/" .. sha1,
    "resolve: an SSH remote on gitlab"
  )
  F.git(proj, { "remote", "set-url", "origin", "git@git.example.invalid:o/r.git" })
  ref.clear_cache()
  r = await(function(done)
    ref.resolve_async({ sha = sha1:sub(1, 8) }, opts, done)
  end)
  H.eq(r.status, "local", "resolve: an unknown host still resolves the commit")
  H.eq(r.url, nil, "resolve: ...without a URL, and without an error")
  r = await(function(done)
    ref.resolve_async(
      { sha = sha1:sub(1, 8) },
      vim.tbl_extend(
        "force",
        opts,
        { hosts = { ["git.example.invalid"] = "github" }, cache = false }
      ),
      done
    )
  end)
  H.eq(r.url, "https://git.example.invalid/o/r/commit/" .. sha1, "resolve: a host from `hosts`")

  -- cache: a known commit is not looked up twice
  ref.clear_cache()
  await(function(done)
    ref.resolve_async({ repo = "proj.nvim", sha = sha1:sub(1, 8) }, opts, done)
  end)
  local broken = vim.tbl_extend("force", opts, { git_cmd = "git-that-does-not-exist" })
  r = await(function(done)
    ref.resolve_async({ repo = "proj.nvim", sha = sha1:sub(1, 8) }, broken, done)
  end)
  H.eq(r.status, "local", "resolve: a known commit comes from the cache, git is not asked again")

  -- ── ambiguous: two commits that share a short prefix ─────────────────────
  local amb = F.init("-amb")
  local stream = {}
  for i = 1, 1800 do
    stream[#stream + 1] = ("commit refs/heads/main\nmark :%d\ncommitter t <t@e.invalid> %d +0000\ndata 2\n%d\n"):format(
      i,
      1700000000 + i,
      i % 10
    )
    if i > 1 then
      stream[#stream + 1] = ("from :%d\n"):format(i - 1)
    end
    stream[#stream + 1] = "\n"
  end
  local fi = vim
    .system({ "git", "-C", amb, "fast-import", "--quiet" }, { stdin = table.concat(stream), text = true })
    :wait()
  H.eq(fi.code, 0, "fixture: fast-import wrote the commits: " .. (fi.stderr or ""))
  local seen, prefix = {}, nil
  local list = F.git(amb, { "rev-list", "main" })
  for h in list:gmatch("%x+") do
    local p = h:sub(1, 4)
    if seen[p] then
      prefix = p
      break
    end
    seen[p] = true
  end
  H.ok(prefix ~= nil, "fixture: two commits share a four-digit prefix")
  if prefix then
    r = await(function(done)
      ref.resolve_async({ sha = prefix }, { dir = amb, cache = false }, done)
    end)
    H.eq(r.status, "ambiguous", "resolve: a prefix that two commits share")
  end
  -- git translates the message `is_ambiguous` reads: it has to be asked in English. A stand-in, because the
  -- translations are not installed everywhere.
  if vim.fn.has("win32") == 0 then
    local fake = vim.fn.tempname()
    vim.fn.writefile({
      "#!/bin/sh",
      'case "$*" in *--show-toplevel*) pwd; exit 0;; esac',
      'if [ "$LC_ALL" = C ]; then echo "error: short object ID abcd is ambiguous" >&2',
      'else echo "Fehler: Kurze Objekt-ID abcd ist mehrdeutig" >&2; fi',
      "exit 128",
    }, fake)
    vim.uv.fs_chmod(fake, 493) -- 0755
    r = await(function(done)
      ref.resolve_async({ sha = "abcd" }, {
        dir = amb,
        cache = false,
        git_cmd = fake,
      }, done)
    end)
    vim.fn.delete(fake)
    H.eq(r.status, "ambiguous", "resolve: ambiguous under a translated git, too")
  end
  H.eq(
    ref.is_ambiguous("error: short object ID abcd is ambiguous"),
    true,
    "is_ambiguous: git's own wording"
  )
  H.eq(ref.is_ambiguous("fatal: Needed a single revision"), false, "is_ambiguous: another failure")

  -- caller-built tables are validated: nothing reaches git or the file system
  r = await(function(done)
    ref.resolve_async({ sha = "--output=x" }, opts, done)
  end)
  H.eq(r.status, "missing", "resolve: a sha that is no hash is refused")
  r = await(function(done)
    ref.resolve_async({ repo = "../proj.nvim", sha = sha1:sub(1, 8) }, opts, done)
  end)
  H.eq(r.status, "no_repo", "resolve: a repo name with a path in it is refused")
  local fok, fwhy = await(function(done)
    ref.fetch_async({ dir = proj, sha = "-x" }, nil, done)
  end)
  H.eq(fok, false, "fetch: a sha that is no hash is refused")
  H.eq(fwhy, "not a hash", "fetch: ...with its reason")

  -- url_async: a missing commit is linked as written
  F.git(proj, { "remote", "set-url", "origin", "https://github.com/WKDSteve/proj.nvim.git" })
  local url = await(function(done)
    ref.url_async({ dir = proj, sha = "abcdef0123", status = "missing" }, opts, done)
  end)
  H.eq(
    url,
    "https://github.com/WKDSteve/proj.nvim/commit/abcdef0123",
    "url_async: a missing commit"
  )

  -- ── lines_async ──────────────────────────────────────────────────────────
  r = await(function(done)
    ref.resolve_async(
      { sha = sha1:sub(1, 8) },
      vim.tbl_extend("force", opts, { cache = false }),
      done
    )
  end)
  local lines, err = await(function(done)
    ref.lines_async(r, nil, done)
  end)
  H.eq(err, nil, "lines: no error")
  H.eq(lines and lines[1], "commit " .. sha1, "lines: the first line names the commit")
  H.ok(table.concat(lines or {}, "\n"):find("first commit", 1, true) ~= nil, "lines: the subject")
  H.ok(
    table.concat(lines or {}, "\n"):find("a.txt", 1, true) ~= nil,
    "lines: the stat names the file"
  )
  H.ok(table.concat(lines or {}, "\n"):find("+one", 1, true) == nil, "lines: no patch by default")
  lines = await(function(done)
    ref.lines_async(r, { patch = true }, done)
  end)
  H.ok(
    table.concat(lines or {}, "\n"):find("+one", 1, true) ~= nil,
    "lines: patch = true shows the diff"
  )
  local _, why = await(function(done)
    ref.lines_async({ status = "missing", sha = "x" }, nil, done)
  end)
  H.ok(why ~= nil, "lines: a commit that is not local gives an error")

  -- ── fetch_async: a commit that exists only in another clone ──────────────
  local origin = F.init("-origin")
  F.write(origin .. "/f.txt", "x\n")
  local o1 = F.commit(origin, "origin one\n")
  local clone = F.tmpdir("-clone")
  F.git(clone, { "init", "-q", "-b", "main" })
  F.git(clone, { "remote", "add", "origin", origin })
  F.git(origin, { "config", "uploadpack.allowAnySHA1InWant", "true" })
  r = await(function(done)
    ref.resolve_async({ sha = o1:sub(1, 8) }, { dir = clone, cache = false }, done)
  end)
  H.eq(r.status, "missing", "fetch: the clone does not have the commit yet")
  local ok, ferr = await(function(done)
    ref.fetch_async(r, { remote = "origin" }, done)
  end)
  H.ok(ok, "fetch: a short hash fetches the remote's branches: " .. tostring(ferr))
  r = await(function(done)
    ref.resolve_async({ sha = o1:sub(1, 8) }, { dir = clone, cache = false }, done)
  end)
  H.eq(r.status, "local", "fetch: the commit is local afterwards")
  -- a full hash is fetched by itself, also when no branch of the remote points at it
  F.write(origin .. "/g.txt", "y\n")
  local o2 = F.commit(origin, "origin two\n")
  F.git(origin, { "checkout", "-q", "--detach", "HEAD" })
  F.git(origin, { "branch", "-q", "-f", "main", o1 })
  r = await(function(done)
    ref.resolve_async({ sha = o2 }, { dir = clone, cache = false }, done)
  end)
  H.eq(r.status, "missing", "fetch: the second commit is not in the clone")
  ok, ferr = await(function(done)
    ref.fetch_async(r, { remote = "origin" }, done)
  end)
  H.ok(ok, "fetch: a full hash is fetched by itself: " .. tostring(ferr))
  r = await(function(done)
    ref.resolve_async({ sha = o2 }, { dir = clone, cache = false }, done)
  end)
  H.eq(r.status, "local", "fetch: ...and is local afterwards")
  ok, ferr = await(function(done)
    ref.fetch_async(
      { dir = clone, sha = "0123456789abcdef0123456789abcdef01234567" },
      { remote = "origin" },
      done
    )
  end)
  H.eq(ok, false, "fetch: a hash the remote does not have fails")
  H.ok(type(ferr) == "string" and ferr ~= "", "fetch: ...with a reason")
  ok, ferr = await(function(done)
    ref.fetch_async({ dir = clone, sha = o1:sub(1, 8) }, { remote = "elsewhere" }, done)
  end)
  H.eq(ok, false, "fetch: a remote the repository does not have is no path either")
  H.eq(ferr, "the repository has no remote elsewhere", "fetch: ...and the reason says so")

  -- ── a repository that names programs in its own configuration ────────────
  -- The program only leaves a file in the temporary folder. POSIX: it is a shell script.
  if vim.fn.has("win32") == 0 then
    local box = F.tmpdir("-programs")
    local marker, program = box .. "/ran", box .. "/program"
    F.write(program, ('#!/bin/sh\necho x > "%s"\nexit 1\n'):format(marker))
    vim.uv.fs_chmod(program, 493) -- 0755
    local function ran()
      local yes = vim.uv.fs_stat(marker) ~= nil
      vim.fn.delete(marker)
      return yes
    end

    -- lines_async: a signed commit that changes a file with a diff driver
    local shown = F.init("-shown")
    F.write(shown .. "/.gitattributes", "*.txt diff=spec\n")
    F.write(shown .. "/a.txt", "one\n")
    local parent = F.commit(shown, "one\n")
    F.write(shown .. "/a.txt", "changed\n")
    F.git(shown, { "add", "-A" })
    F.write(
      box .. "/object",
      table.concat({
        "tree " .. F.git(shown, { "write-tree" }),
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
    local signed = F.git(shown, { "hash-object", "-t", "commit", "-w", box .. "/object" })
    for _, key in ipairs({
      "diff.spec.textconv",
      "diff.spec.command",
      "diff.external",
      "gpg.program",
      "core.pager",
      "core.fsmonitor",
    }) do
      F.git(shown, { "config", key, program })
    end
    F.git(shown, { "config", "log.showSignature", "true" })
    ran()
    for _, patch in ipairs({ false, true }) do
      lines, err = await(function(done)
        ref.lines_async(
          { status = "local", sha = signed, full = signed, dir = shown },
          { patch = patch },
          done
        )
      end)
      local what = patch and "lines with the patch" or "lines"
      H.eq(err, nil, what .. ": no error")
      H.ok(
        table.concat(lines or {}, "\n"):find(patch and "+changed" or "a.txt", 1, true) ~= nil,
        what .. ": the commit is shown"
      )
      H.eq(ran(), false, what .. ": no program of the repository ran")
    end

    -- fetch_async: hooks
    F.git(origin, { "checkout", "-q", "main" })
    F.write(origin .. "/h.txt", "z\n")
    local o3 = F.commit(origin, "origin three\n")
    for _, hook in ipairs({ "reference-transaction", "pre-auto-gc" }) do
      F.write(clone .. "/.git/hooks/" .. hook, ('#!/bin/sh\necho x > "%s"\n'):format(marker))
      vim.uv.fs_chmod(clone .. "/.git/hooks/" .. hook, 493)
    end
    ok, ferr = await(function(done)
      ref.fetch_async({ dir = clone, sha = o3:sub(1, 8) }, nil, done)
    end)
    H.ok(ok, "fetch: works beside the hooks: " .. tostring(ferr))
    H.eq(ran(), false, "fetch: no hook of the repository ran")

    -- fetch_async: a setting of the repository that starts a program
    for _, key in ipairs({
      "core.sshCommand",
      "core.askPass",
      "core.gitProxy",
      "core.alternateRefsCommand",
      "credential.helper",
      "credential.https://example.invalid.helper",
      "remote.origin.uploadpack",
      "remote.origin.vcs",
      "fetch.bundleURI",
    }) do
      F.git(clone, { "config", key, program })
      ok, ferr = await(function(done)
        ref.fetch_async({ dir = clone, sha = o3:sub(1, 8) }, nil, done)
      end)
      H.eq(ok, false, "fetch: refused with " .. key)
      H.ok(
        tostring(ferr):lower():find("sets " .. key:lower(), 1, true) ~= nil,
        "fetch: ...and the reason names it: " .. tostring(ferr)
      )
      H.eq(ran(), false, "fetch: ...without running it")
      F.git(clone, { "config", "--unset", key })
    end

    -- fetch_async: a transport that is a command, allowed by the repository itself
    F.git(clone, { "remote", "set-url", "origin", "ext::" .. program })
    F.git(clone, { "config", "protocol.ext.allow", "always" })
    ok = await(function(done)
      ref.fetch_async({ dir = clone, sha = o3:sub(1, 8) }, nil, done)
    end)
    H.eq(ok, false, "fetch: no ext transport")
    H.eq(ran(), false, "fetch: ...so its command did not run")
    F.git(clone, { "config", "--unset", "protocol.ext.allow" })
    F.git(clone, { "remote", "set-url", "origin", origin })

    -- the user's own configuration stays in force: the same settings there do not stop a fetch
    local global = box .. "/gitconfig"
    F.write(
      global,
      ('[core]\n\tsshCommand = "%s"\n[credential]\n\thelper = store\n'):format(program)
    )
    local before = vim.env.GIT_CONFIG_GLOBAL
    vim.env.GIT_CONFIG_GLOBAL = global
    ok, ferr = await(function(done)
      ref.fetch_async({ dir = clone, sha = o3:sub(1, 8) }, nil, done)
    end)
    H.ok(ok, "fetch: a setting of the user is no reason to refuse: " .. tostring(ferr))
    F.git(clone, { "remote", "set-url", "origin", "ssh://git@example.invalid/r.git" })
    ok = await(function(done)
      ref.fetch_async({ dir = clone, sha = o3:sub(1, 8) }, nil, done)
    end)
    H.eq(ok, false, "fetch: the stand-in for ssh fails")
    H.eq(ran(), true, "fetch: ...and it was the user's sshCommand that was asked")
    vim.env.GIT_CONFIG_GLOBAL = before
  end

  F.cleanup()
end
