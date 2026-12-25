-- TESTS/path_glob_spec.lua — lib.nvim.fs.path_glob and its two callers, the Lua walk of lib.nvim.fs.fast
-- (`exclude`) and the files picker of lib.nvim.pick.fallback (`glob`). The matcher made for Neovim 0.11 gives the
-- answers of 0.12's `vim.glob`, which are written out here, so the table holds on both and on 0.12 for both ways.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop
  local path_glob = require("lib.nvim.fs.path_glob")

  -- ── the matcher ──────────────────────────────────────────────────────────────
  -- glob, what it matches, what it does not
  local CASES = {
    { "*.md", { "a.md", ".md" }, { "a/b.md", "a.mdx" } },
    { "**", { "a", "a/b" }, {} },
    { "docs/**", { "docs/a", "docs/a/b" }, { "docs", "doc/a" } },
    { "docs/**/*.md", { "docs/a.md", "docs/a/b.md" }, { "a.md", "docs/a.txt" } },
    { "a/**/b", { "a/b", "a/x/y/b" }, { "a/xb", "ab" } },
    { "lib?", { "libs" }, { "lib", "lib/", "libss" } },
    { "[ab].md", { "a.md", "b.md" }, { "c.md", "[ab].md" } },
    { "[a-cx]", { "a", "c", "x" }, { "d", "-" } },
    { "[-a]", { "-", "a" }, { "b" } },
    { "[!a-c]", { "d" }, { "b", "/" } },
    { "a[+-9]b", { "a5b" }, { "a/b" } },
    { "a[]", { "a[]" }, { "a" } },
    { "[^\\]", { "^", "\\" }, { "a" } },
    { "*.{lua,txt}", { "a.lua", "a.txt" }, { "a.md", "a.{lua,txt}" } },
    { "{a,{b,c}}", { "a", "b", "c" }, { "{b" } },
    { "x{a,}", { "x", "xa" }, { "a" } },
    { "{lua/**,docs}/a", { "lua/a", "lua/x/y/a", "docs/a" }, { "a", "docs/x/a", "docsa" } },
    { "{**,b}/a", { "a", "x/a", "b/a" }, { "xa" } },
    { "a\\*", { "a*" }, { "ab" } },
    { "a.b+c~$", { "a.b+c~$" }, { "axb+c~$", "a.bbc~$" } },
    { "Ab", { "Ab" }, { "ab" } },
    -- where `vim.glob` of 0.12 is off: a `-` behind a class, more than one run of `*`
    { "v[0-9]-*.md", { "v1-x.md" }, { "v1x.md" } },
    { "x[0-9]-[0-9]", { "x1-2" }, { "x12" } },
    { "[!a]-b", { "x-b" }, { "a-b" } },
    { "{[ab],c}-x", { "a-x", "c-x" }, { "ax", "d-x" } },
    { "*b*b", { "bb", ".bbab" }, { "b", "ba" } },
    { "*a*a", { "aabaaaa" }, { "ab" } },
    { "**/{*.ts,*.js}", { "a.ts", "x/y/b.js" }, { "a.md" } },
    { "**/{a,b}/**", { "a/x", "q/b/y/z" }, { "q/c/y" } },
    { "{src,test}/**/*.lua", { "src/a.lua", "test/x/b.lua" }, { "a.lua", "src/a.md" } },
  }

  local BROKEN =
    { "[ab", "ab]", "{a,b", "a}", "{a}", "{}", "a**", "**a", "a/***", "[z-a]", "a\\", "a//b" }

  for _, name in ipairs({ "compile", "compile_own" }) do
    for _, case in ipairs(CASES) do
      local matches = path_glob[name](case[1])
      ok(matches ~= nil, name .. " takes " .. case[1])
      if matches then
        for _, path in ipairs(case[2]) do
          eq(matches(path), true, name .. ": " .. case[1] .. " matches " .. path)
        end
        for _, path in ipairs(case[3]) do
          eq(matches(path), false, name .. ": " .. case[1] .. " does not match " .. path)
        end
      end
    end
    for _, glob in ipairs(BROKEN) do
      eq(path_glob[name](glob), nil, name .. " refuses " .. glob)
    end
  end

  -- half of the braces is broken: refused where the glob is read here, `vim.glob` of 0.12 takes some of them
  for _, glob in ipairs({ "{a*,b}*", "{a,[b}", "{,a}**" }) do
    eq(path_glob.compile_own(glob), nil, "one broken branch: " .. glob)
  end

  eq(path_glob.compile_own(("{"):rep(20000) .. "a,b" .. ("}"):rep(20000)), nil, "too deep: refused")

  do
    local cpo, ignorecase = vim.o.cpoptions, vim.o.ignorecase
    vim.o.cpoptions, vim.o.ignorecase = cpo .. "l", true
    local matches = path_glob.compile_own("[ab].md")
    local after = vim.o.cpoptions
    local small, big = matches and matches("a.md"), matches and matches("A.md")
    vim.o.cpoptions, vim.o.ignorecase = cpo, ignorecase
    eq(after, cpo .. "l", "'cpoptions' is left as it was")
    eq(small, true, "'cpoptions' with l: a class still works")
    eq(big, false, "'ignorecase' does not reach the matcher")
  end

  do
    -- the walk asks from a libuv callback
    local matches = assert(path_glob.compile_own("**/[ab].{o,a}"))
    local answer, failed
    local timer = assert(uv.new_timer())
    timer:start(0, 0, function()
      local called, result = pcall(matches, "x/y/a.o")
      answer, failed = result, not called
      timer:close()
    end)
    vim.wait(2000, function()
      return answer ~= nil
    end, 5)
    eq(failed, false, "the matcher may be called in a fast callback")
    eq(answer, true)
  end

  for _, glob in ipairs({ ("{*a,b}"):rep(33), ("*a"):rep(20) .. "*b" }) do
    local matches = assert(path_glob.compile_own(glob))
    local from = uv.hrtime()
    eq(matches(("a"):rep(200) .. "c"), false, "full of wildcards")
    ok((uv.hrtime() - from) / 1e6 < 5000, "takes no time that grows out of hand")
  end

  -- random globs, both ways side by side (needs the strict `vim.glob` of 0.12 as the measure)
  if path_glob.native() then
    local atoms =
      { "a", "b", "c", ".", "/", "*", "**", "?", "[ab]", "[!a]", "[a-c]", "{", "}", "," }
    vim.list_extend(atoms, { "-", "\\*" })
    local letters = { "a", "b", "c", ".", "/", "-", "*" }
    local state = 20261225
    local function random(n)
      state = (state * 48271) % 2147483647
      return state % n + 1
    end
    local function make(list, max)
      local out = {}
      for _ = 1, random(max + 1) - 1 do
        out[#out + 1] = list[random(#list)]
      end
      return table.concat(out)
    end
    local paths = { "" }
    for _ = 1, 100 do
      paths[#paths + 1] = make(letters, 7)
    end
    local compared, differing = 0, {}
    for _ = 1, 20000 do
      local glob = make(atoms, 7)
      -- where `vim.glob` itself is off: a `-` behind a class, and more than one run of `*`
      local stars = select(2, glob:gsub("%*+", ""))
      if not glob:find("]-", 1, true) and stars < 2 then
        local own = path_glob.compile_own(glob)
        local taken, pattern = pcall(vim.glob.to_lpeg, glob)
        if own and taken then
          compared = compared + 1
          for _, path in ipairs(paths) do
            if own(path) ~= (pattern:match(path) ~= nil) then
              differing[#differing + 1] = glob .. " on " .. path
              break
            end
          end
        elseif taken then
          differing[#differing + 1] = glob .. " is refused here only"
        elseif own then
          differing[#differing + 1] = glob .. " is refused by vim.glob only"
        end
      end
    end
    ok(compared > 2000, "enough random globs were compared: " .. compared)
    eq(table.concat(differing, "; ", 1, math.min(#differing, 5)), "", "random globs: same answers")
  else
    H.skipped("path_glob against vim.glob", "needs Neovim 0.12")
  end

  -- ── the callers, on a `vim.glob` as lax as that of Neovim 0.11 ───────────────
  -- Stands for 0.11: takes every glob and finds nothing for the ones it does not understand.
  local function lax()
    return vim.lpeg.P(false)
  end

  --- `fn` with fresh modules that see the lax `vim.glob`.
  local function on_lax_glob(fn)
    local names = { "lib.nvim.fs.path_glob", "lib.nvim.fs.fast" }
    local kept = {}
    for _, name in ipairs(names) do
      kept[name], package.loaded[name] = package.loaded[name], nil
    end
    local done, err = pcall(H.with_patched, vim.glob, "to_lpeg", lax, fn)
    for _, name in ipairs(names) do
      package.loaded[name] = kept[name]
    end
    if not done then
      error(err, 0)
    end
  end

  local root = vim.fn.tempname()
  vim.fn.mkdir(root .. "/sub", "p")
  for _, name in ipairs({ "a.o", "c.a", "d.c", "d.h", "e.lua", "f.md", "sub/b.o", "sub/g.txt" }) do
    vim.fn.writefile({ "x" }, root .. "/" .. name)
  end

  ---@param paths string[]
  local function names_of(paths)
    local out = {}
    for _, path in ipairs(paths) do
      out[#out + 1] = path:match("/(sub/[^/]+)$") or path:match("[^/]+$")
    end
    table.sort(out)
    return table.concat(out, ",")
  end

  on_lax_glob(function()
    local fast = require("lib.nvim.fs.fast")
    local function listed(exclude)
      local found, finished
      fast.list_all(root, { tier = "lua", ignore = "none", exclude = exclude }, function(paths)
        found, finished = paths, true
      end)
      vim.wait(5000, function()
        return finished
      end, 5)
      return names_of(found or {})
    end
    eq(listed({ "*.[oa]" }), "d.c,d.h,e.lua,f.md,sub/g.txt", "exclude: a class")
    eq(listed({ "[!a].o" }), "a.o,c.a,d.c,d.h,e.lua,f.md,sub/g.txt", "exclude: a negated class")
    eq(listed({ "{*.o,*.a}" }), "d.c,d.h,e.lua,f.md,sub/g.txt", "exclude: stars in braces")
    eq(listed({ "sub/[ab].o" }), "a.o,c.a,d.c,d.h,e.lua,f.md,sub/g.txt", "exclude: a path")

    local fallback = require("lib.nvim.pick.fallback")
    --- What the files picker would show for `glob`, and what it said instead.
    local function picked(glob)
      local found, said, finished = {}, {}, false
      local cancelled = false
      local opened = false
      H.with_patched(vim, "notify", function(msg)
        said[#said + 1] = msg
      end, function()
        H.with_patched(fallback, "list", function(list_opts)
          opened = true
          list_opts.items(function(batch, last)
            for _, item in ipairs(batch) do
              found[#found + 1] = item.file
            end
            finished = finished or last == true
          end)
        end, function()
          fallback.files({
            roots = { root },
            glob = glob,
            on_cancel = function()
              cancelled = true
            end,
          })
          vim.wait(5000, function()
            return finished or cancelled
          end, 5)
        end)
      end)
      return { files = names_of(found), said = said, opened = opened, cancelled = cancelled }
    end

    eq(picked("*.[ch]").files, "d.c,d.h", "picker: a class")
    eq(picked("{*.lua,*.md}").files, "e.lua,f.md", "picker: stars in braces")
    eq(picked("sub/*.{o,txt}").files, "sub/b.o,sub/g.txt", "picker: a path")

    local broken = picked("[ab")
    eq(broken.opened, false, "picker: a broken glob opens nothing")
    eq(broken.cancelled, true, "picker: ... and ends with on_cancel")
    ok(
      broken.said[1] and broken.said[1]:find("invalid glob: [ab", 1, true) ~= nil,
      "... and says why"
    )
  end)

  vim.fn.delete(root, "rf")
end
