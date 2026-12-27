-- TESTS/composer_path_blank_spec.lua — a path picked with <Tab> is read back as that one path.
--
-- The names come from the disk as they are; on the command line a blank splits them unless it is escaped.

return function(H)
  local eq, ok = H.eq, H.ok
  local composer = require("lib.nvim.bindings.usercmd.composer")
  local argtypes = require("lib.nvim.bindings.usercmd.composer.argtypes")

  local root = vim.fs.normalize(vim.fn.tempname()) .. "-blank"
  local sub = root .. "/my files"
  vim.fn.mkdir(sub .. "/in ner", "p")
  vim.fn.writefile({ "x" }, sub .. "/a b.txt")
  vim.fn.writefile({ "x" }, root .. "/plain.txt")

  local got
  local function run(ctx)
    got = ctx
  end

  composer.verb("LibPathBlank", {
    routes = {
      { path = { "one" }, args = { { name = "p", type = "PATH" } }, run = run },
      { path = { "file" }, args = { { name = "p", type = "FILE" } }, run = run },
      { path = { "dir" }, args = { { name = "p", type = "DIR" } }, run = run },
      { path = { "all" }, args = { { name = "p", type = "PATH", greedy = true } }, run = run },
      { path = { "flag" }, flags = { { name = "in", type = "PATH" } }, run = run },
      { path = { "kv" }, kv = { { key = "in", type = "PATH" } }, run = run },
    },
  })

  ---Complete the end of `line`, run the line with the candidate that ends in `tail`, give the context.
  ---@param line string  # up to the word under the cursor
  ---@param lead string  # that word
  ---@param tail string  # the end of the wanted name, as it is on disk
  local function pick(line, lead, tail)
    local found
    for _, candidate in ipairs(vim.fn.getcompletion(line .. lead, "cmdline")) do
      local plain = candidate:gsub("\\ ", " ")
      if plain:sub(-#tail) == tail then
        found = candidate
      end
    end
    ok(found, "offered: " .. tail .. " for " .. line .. lead)
    got = nil
    vim.cmd(line .. found)
    return got, found
  end

  ---The same file, whatever separator the completion writes.
  local function same(value, want, what)
    eq(vim.fs.normalize(value or ""), vim.fs.normalize(want), what)
  end

  local ctx, inserted = pick("LibPathBlank one ", root .. "/", "my files/")
  same(ctx.args.p, sub, "PATH: a folder with a blank")
  eq(#ctx.rest, 0, "PATH: nothing left over")
  -- and on from what was inserted: the lead is the escaped form
  ctx = pick("LibPathBlank one ", inserted, "a b.txt")
  same(ctx.args.p, sub .. "/a b.txt", "PATH: the next level")
  ctx = pick("LibPathBlank file ", inserted, "a b.txt")
  same(ctx.args.p, sub .. "/a b.txt", "FILE")
  ctx = pick("LibPathBlank dir ", inserted, "in ner/")
  same(ctx.args.p, sub .. "/in ner", "DIR")
  ctx = pick("LibPathBlank all ", inserted, "a b.txt")
  same(ctx.args.p, sub .. "/a b.txt", "greedy PATH")
  ctx = pick("LibPathBlank flag ", "--in=" .. inserted, "a b.txt")
  same(ctx.flags["in"], sub .. "/a b.txt", "flag value")
  ctx = pick("LibPathBlank kv ", "in=" .. inserted, "a b.txt")
  same(ctx.kv["in"], sub .. "/a b.txt", "key=value")

  -- a name without a blank is offered as it was
  local _, plain = pick("LibPathBlank one ", root .. "/pl", "plain.txt")
  ok(
    not plain:find("\\ ", 1, true) and not plain:find("\\\\", 1, true),
    "no blank: unchanged: " .. plain
  )

  -- Windows spellings, from a stubbed completer: what is offered is read back as the same path
  local real = argtypes.get("PATH")
  local offered = {
    [[C:\Program Files\]],
    [[C:\Users\me\]],
    [[C:\a\ leading.txt]],
    [[\\server\share\My Docs\x.txt]],
  }
  argtypes.register("PATH", {
    validate = function(raw)
      return true, raw, nil
    end,
    complete = function()
      return offered
    end,
  })
  local passed, err = pcall(function()
    for _, route in ipairs({ "one", "all" }) do
      -- a normal and a greedy argument; matched by what is read back, the order is the completer's
      local candidates = vim.fn.getcompletion("LibPathBlank " .. route .. " ", "cmdline")
      eq(#candidates, #offered, "windows: all offered for " .. route)
      for i, candidate in ipairs(candidates) do
        got = nil
        vim.cmd("LibPathBlank " .. route .. " " .. candidate)
        eq(got and got.args.p, offered[i], "windows: read back by " .. route .. ": " .. candidate)
      end
      eq(candidates[2], offered[2], "windows: a path the line reads as it is stays as it is")
    end
  end)
  argtypes.register("PATH", real)

  -- ── `--in <Tab>`, the value as a word of its own ─────────────────────────
  local ran, value = pcall(function()
    local first = pick("LibPathBlank flag --in ", root .. "/", "my files/")
    same(first.flags["in"], sub, "--in <Tab>: a folder with a blank")
    local _, word = pick("LibPathBlank flag --in ", root .. "/", "my files/")
    local second = pick("LibPathBlank flag --in ", word, "a b.txt")
    same(second.flags["in"], sub .. "/a b.txt", "--in <Tab>: the next level")
  end)

  vim.fn.delete(root, "rf")

  -- ── UNC, from a stubbed completer: accept, complete further, run ─────────
  -- No network: the completer offers what begins with the lead it gets, and remembers that lead.
  local share = [[\\srv\share\]]
  local names = {
    share,
    share .. [[plain\]],
    share .. [[plain\x.txt]],
    share .. [[my dir\]],
    share .. [[my dir\a b.txt]],
  }
  local leads = {}
  argtypes.register("PATH", {
    validate = function(raw)
      return true, raw, nil
    end,
    complete = function(lead)
      leads[#leads + 1] = lead
      return vim.tbl_filter(function(name)
        return vim.startswith(name, lead)
      end, names)
    end,
  })
  composer.verb("LibPathQuoted", {
    quotes = true,
    routes = {
      { path = { "one" }, args = { { name = "p", type = "PATH" } }, run = run },
      { path = { "all" }, args = { { name = "p", type = "PATH", greedy = true } }, run = run },
      { path = { "flag" }, flags = { { name = "in", type = "PATH" } }, run = run },
    },
  })
  local unc_ran, unc_err = pcall(function()
    for _, verb in ipairs({ "LibPathBlank", "LibPathQuoted" }) do
      for _, form in ipairs({ "one ", "all ", "flag --in=", "flag --in " }) do
        local assigned = form:sub(-1) == "="
        local line = verb .. " " .. (assigned and "flag " or form)
        local lead = assigned and "--in=" or ""
        local what = verb .. " " .. form
        ---The candidate of `line .. lead` that stands for `want`, run and compared.
        local function accept(typed, want)
          leads = {}
          local found
          for _, candidate in ipairs(vim.fn.getcompletion(line .. typed, "cmdline")) do
            got = nil
            vim.cmd(line .. candidate)
            local back = got and (got.args.p or got.flags["in"])
            if back == want then
              found = candidate
            end
          end
          ok(found, what .. ": offered and read back: " .. want .. " after " .. typed)
          return found
        end
        -- the share itself, then on from what was inserted
        local word = accept(lead, share)
        for _, next_ in ipairs({ { "pl", [[plain\x.txt]] }, { "my", [[my dir\a b.txt]] } }) do
          local typed = word .. next_[1]
          local deeper = accept(typed, share .. next_[2])
          ok(deeper, what .. ": the level below")
          eq(
            leads[1],
            share .. next_[1],
            what .. ": the completer gets the path, not its escaped form"
          )
        end
      end
    end
    -- typed as a UNC path, a greedy argument hands it over as such
    leads = {}
    vim.fn.getcompletion("LibPathBlank all " .. share, "cmdline")
    eq(leads[1], share, "greedy: a typed UNC lead")
  end)
  argtypes.register("PATH", real)
  pcall(vim.api.nvim_del_user_command, "LibPathQuoted")

  -- ── checkhealth does not show the hint ────────────────────────────────────
  local health_ran, health_err = pcall(function()
    local lines = {}
    local saved, check_name = {}, "lib.nvim.bindings.usercmd.composer.check"
    local loaded = package.loaded[check_name]
    for _, level in ipairs({ "start", "ok", "warn", "error", "info" }) do
      saved[level] = vim.health[level]
      vim.health[level] = function(msg)
        lines[#lines + 1] = level .. ": " .. msg
      end
    end
    package.loaded[check_name] = nil
    local good, why = pcall(function()
      composer.verb("LibPathHint", { routes = { { path = { "delete" }, run = run } } })
      eq(#composer.hints() > 0, true, "health: there is a hint to leave out")
      composer.checkhealth("LibPathHint")
    end)
    for level, fn in pairs(saved) do
      vim.health[level] = fn
    end
    package.loaded[check_name] = loaded
    pcall(vim.api.nvim_del_user_command, "LibPathHint")
    assert(good, why)
    eq(
      table.concat(lines, "|"),
      "start: LibPathHint: routes|ok: :LibPathHint delete",
      "health: no hint line"
    )
  end)

  pcall(vim.api.nvim_del_user_command, "LibPathBlank")
  for _, result in ipairs({
    { passed, err },
    { ran, value },
    { unc_ran, unc_err },
    { health_ran, health_err },
  }) do
    if not result[1] then
      error(result[2], 0)
    end
  end
end
