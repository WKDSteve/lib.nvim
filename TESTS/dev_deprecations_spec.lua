-- TESTS/dev_deprecations_spec.lua — lib.nvim.dev.deprecations: deprecated-call
-- detection (comment/string masking, long-bracket state, suppression, version
-- gate), the root walk, the :checkhealth section and the BufWritePost watcher.

return function(H)
  local eq, ok = H.eq, H.ok
  local dep = require("lib.nvim.dev.deprecations")

  local function ids(findings)
    local out = {}
    for _, f in ipairs(findings) do
      out[#out + 1] = ("%d:%d:%s"):format(f.lnum, f.col, f.id)
    end
    return table.concat(out, " ")
  end

  -- Plain hits, column and replacement ------------------------------------
  local found = dep.scan_lines({
    "local t = vim.loop.now()",
    "vim.api.nvim_buf_set_option(0, 'ft', 'lua')",
    "vim.api.nvim_exec2('echo 1', {})",
    "vim.api.nvim_exec_lua('return 1', {})",
    "local x = vim.loopy",
  })
  eq(ids(found), "1:11:vim.loop 2:9:nvim_buf_set_option", "hits with byte columns, frontiers hold")
  eq(found[1].replacement, "vim.uv", "the replacement travels with the finding")
  eq(found[1].since, "0.10", "the deprecating version travels with the finding")
  eq(
    dep.format(found[1]),
    "1:11 vim.loop -> vim.uv (deprecated since 0.10)",
    "format() renders one finding"
  )

  eq(
    ids(dep.scan_lines({ "local a, b = vim.loop.now(), vim.loop.hrtime()" })),
    "1:14:vim.loop 1:30:vim.loop",
    "every occurrence on a line is reported"
  )

  -- `unless`: a line that already carries the replacement as a fallback.
  eq(#dep.scan_lines({ "local uv = vim.uv or vim.loop" }), 0, "a vim.uv fallback line is clean")

  -- Comments and strings are masked ----------------------------------------
  eq(#dep.scan_lines({ "-- vim.loop.now()" }), 0, "a comment line is not a call")
  eq(#dep.scan_lines({ "local n = 1 -- was vim.loop.now()" }), 0, "a trailing comment is masked")
  eq(#dep.scan_lines({ 'local s = "vim.loop.now()"' }), 0, "a double-quoted string is masked")
  eq(
    #dep.scan_lines({ "local s = 'it''s vim.loop'" }),
    0,
    "adjacent single-quoted strings are masked"
  )
  eq(
    #dep.scan_lines({ 'local s = "a \\" vim.loop"' }),
    0,
    "an escaped quote does not end the string"
  )
  eq(
    ids(dep.scan_lines({ 'local s = "x" .. tostring(vim.loop.now())' })),
    "1:27:vim.loop",
    "code after a closed string is still scanned"
  )

  -- Long strings and block comments across lines.
  eq(
    ids(dep.scan_lines({
      "local doc = [[",
      "vim.loop.now()",
      "]] local t = vim.loop.now()",
      "--[==[",
      "vim.highlight.on_yank()",
      "]==]",
      "vim.loop.now()",
    })),
    "3:14:vim.loop 7:1:vim.loop",
    "long-bracket state is carried across lines and closed again"
  )
  eq(#dep.scan_lines({ "local s = [=[ vim.loop ]=]" }), 0, "a one-line long string is masked")
  eq(
    ids(dep.scan_lines({ "local s = [[ ]=] still inside", "vim.loop ]]", "vim.loop" })),
    "3:1:vim.loop",
    "only the matching level closes a long string"
  )
  eq(dep.mask("a('x') -- c", nil), "a(   )     ", "mask() keeps the length and blanks the rest")
  local _, still_open = dep.mask("x = [==[ open", nil)
  eq(still_open, "]==]", "mask() hands the open delimiter to the next line")

  -- Suppression markers ------------------------------------------------------
  eq(
    ids(dep.scan_lines({
      "---@diagnostic disable-next-line: deprecated",
      "local a = vim.loop.now()",
      "local b = vim.loop.now() ---@diagnostic disable-line: deprecated",
      "local c = vim.loop.now()",
    })),
    "4:11:vim.loop",
    "LuaLS deprecated markers silence exactly their line"
  )

  -- Version gate and custom rules ------------------------------------------
  local future = { id = "future", pattern = "fut%(", replacement = "now()", since = "99.0" }
  local past = { id = "past", pattern = "old%(", replacement = "new()", since = "0.1" }
  eq(
    ids(dep.scan_lines({ "fut() old()" }, { rules = { future, past } })),
    "1:7:past",
    "a rule newer than the running Neovim is skipped"
  )
  local keyed = { id = "k", key = "zzz", pattern = "old%(", replacement = "new()", since = "0.1" }
  eq(#dep.scan_lines({ "old()" }, { rules = { keyed } }), 0, "an explicit key gates the pattern")
  eq(
    #dep.scan_lines({ "old() -- zzz" }, { rules = { keyed } }),
    1,
    "a line with the key runs the pattern"
  )
  eq(
    ids(dep.scan_lines({ "old() vim.loop" }, { extra_rules = { past } })),
    "1:1:past 1:7:vim.loop",
    "extra_rules extend the defaults"
  )
  eq(
    #dep.scan_lines({ "vim.loop", "vim.loop" }, { max_lines = 1 }),
    0,
    "max_lines skips a long input"
  )

  -- The default table, rule by rule -----------------------------------------
  -- Scanned as if by the given Neovim, so that every CI version checks every rule.
  local function as_nvim(minor, fn)
    local real = vim.fn.has
    H.with_patched(vim.fn, "has", function(feature)
      local wanted = tostring(feature):match("^nvim%-0%.(%d+)")
      return wanted and (tonumber(wanted) <= minor and 1 or 0) or real(feature)
    end, fn)
  end
  local function src(text)
    return vim.split(text, "\n", { plain = true })
  end

  -- { rule id, the deprecated form, forms that are fine, ... }
  local examples = {
    {
      "terminal_job_id",
      "local j = vim.b[buf].terminal_job_id",
      "vim.b.terminal_job_id = 1",
      "local j = vim.bo[buf].channel",
    },
    {
      "vim.lsp.diagnostic.get_line_diagnostics",
      "vim.lsp.diagnostic.get_line_diagnostics()",
      "vim.diagnostic.get(0)",
    },
    {
      "vim.lsp.for_each_buffer_client",
      "vim.lsp.for_each_buffer_client(0, f)",
      "vim.lsp.get_clients({ bufnr = 0 })",
    },
    {
      "vim.lsp.util.trim_empty_lines",
      "vim.lsp.util.trim_empty_lines(l)",
      "util.trim_empty_lines(l)",
    },
    {
      "vim.lsp.util.try_trim_markdown_code_blocks",
      "vim.lsp.util.try_trim_markdown_code_blocks(l)",
      "trim(l)",
    },
    {
      "vim.lsp.util.set_lines",
      "vim.lsp.util.set_lines(a, b, c)",
      "vim.lsp.util.apply_text_edits(e, 0, enc)",
    },
    { "vim.lsp.util.lookup_section", "vim.lsp.util.lookup_section(t, s)", "vim.tbl_get(t, s)" },
    { "vim.lsp.buf.completion", "vim.lsp.buf.completion()", "vim.lsp.completion.get()" },
    {
      "vim.lsp.with",
      "vim.lsp.with(vim.lsp.handlers.hover, {})",
      "vim.lsp.buf.hover({ border = b })",
    },
    { "vim.region", "vim.region(0, a, b, m, true)", "vim.fn.getregionpos(a, b)" },
    {
      "vim.validate{...}",
      "vim.validate({ name = { name, 'string' } })",
      "vim.validate('name', name, 'string')",
      "vim.validate(name, { 1 }, 'table')",
      "if vim.fn.has('nvim-0.11') == 1 then\n  new()\nelse\n  vim.validate({ name = { name, 'string' } })\nend",
    },
    {
      "vim.str_utfindex",
      "local i = vim.str_utfindex(line)",
      "vim.str_utfindex(line, 'utf-16')",
      "vim.str_utfindex(line, encoding)",
      "vim.str_utfindex(line, 'utf-16', col)",
    },
    {
      "vim.str_utfindex",
      "local i = vim.str_utfindex(line, col)",
      "vim.str_utfindex(line, enc, col, false)",
    },
    {
      "vim.str_byteindex",
      "vim.str_byteindex(line, col)",
      "vim.str_byteindex(line, 'utf-16', col)",
    },
    {
      "win_id",
      "vim.diagnostic.jump({ count = 1, win_id = w })",
      "foo({ win_id = w })",
      "vim.diagnostic.jump({ winid = w })",
    },
    {
      "cursor_position",
      "vim.diagnostic.get_next({\n  cursor_position = p,\n})",
      "foo({\n  cursor_position = p,\n})",
    },
    {
      "client.request",
      "client.request('textDocument/hover', params)",
      "client:request('textDocument/hover', params)",
      "client.request('GET', url)",
      "client.request(client, 'textDocument/hover')",
      "-- client.request('textDocument/hover')",
    },
    {
      "client.request_sync",
      "client.request_sync('a/b', p, 1000, 0)",
      "client:request_sync('a/b', p, 1000, 0)",
    },
    {
      "client.notify",
      "client.notify('$/progress', p)",
      "client:notify('$/progress', p)",
      "client.notify('done')",
    },
    {
      "client.supports_method",
      "if client.supports_method('a/b') then",
      "if client.supports_method and client:supports_method('a/b') then",
    },
    {
      "client.cancel_request",
      "client.cancel_request(id)",
      "client:cancel_request(id)",
      "client.cancel_request(client, id)",
    },
    {
      "client.is_stopped",
      "if client.is_stopped() then",
      "if client:is_stopped() then",
      "client.is_stopped(client)",
    },
    { "client.stop", "client.stop()", "client:stop()", "pcall(client.stop, client)" },
    {
      "vim.lsp.get_buffers_by_client_id",
      "vim.lsp.get_buffers_by_client_id(1)",
      "vim.lsp.get_client_by_id(1)",
    },
    { "vim.lsp.stop_client", "vim.lsp.stop_client(id)", "client:stop()" },
    {
      "vim.lsp.client_is_stopped",
      "vim.lsp.client_is_stopped(id)",
      "vim.lsp.get_client_by_id(id)",
    },
    {
      "vim.lsp.set_log_level",
      "vim.lsp.set_log_level('debug')",
      "vim.lsp.log.set_level('debug')",
      "dap.set_log_level('x')",
    },
    { "vim.lsp.get_log_path", "vim.lsp.get_log_path()", "vim.lsp.log.get_filename()" },
    { "vim.lsp.log.should_log", "vim.lsp.log.should_log(1)", "vim.lsp.log.set_format_func(f)" },
    {
      "vim.lsp.util.stylize_markdown",
      "vim.lsp.util.stylize_markdown(b, c, o)",
      "vim.treesitter.start(b, 'markdown')",
    },
    {
      "vim.lsp.codelens.refresh",
      "vim.lsp.codelens.refresh({ bufnr = 0 })",
      "vim.lsp.codelens.run()",
      "if vim.lsp.codelens.enable then\n  new()\nelse\n  vim.lsp.codelens.refresh()\nend",
    },
    { "vim.lsp.codelens.clear", "vim.lsp.codelens.clear()", "vim.lsp.codelens.enable(false)" },
    {
      "vim.lsp.codelens.display",
      "vim.lsp.codelens.display(l, 0, 1)",
      "vim.lsp.codelens.enable(true)",
    },
    { "vim.lsp.codelens.save", "vim.lsp.codelens.save(l, 0, 1)", "vim.lsp.codelens.enable(true)" },
    {
      "vim.lsp.codelens.on_codelens",
      "h = vim.lsp.codelens.on_codelens",
      "vim.lsp.codelens.enable(true)",
    },
    {
      "vim.lsp.semantic_tokens.start",
      "vim.lsp.semantic_tokens.start(0, 1)",
      "vim.lsp.semantic_tokens.enable(true)",
    },
    {
      "vim.lsp.semantic_tokens.stop",
      "vim.lsp.semantic_tokens.stop(0, 1)",
      "vim.lsp.semantic_tokens.enable(false)",
    },
    {
      "vim.diff",
      "local d = vim.diff(a, b)",
      "local d = (vim.text and vim.text.diff) or vim.diff",
      "nvim.diff(a, b)",
      "if vim.fn.has('nvim-0.12') == 1 then\n  return new(a, b)\nend\nreturn vim.diff(a, b)",
    },
    {
      "vim.diagnostic.jump float",
      "vim.diagnostic.jump({ count = 1, float = true })",
      "vim.diagnostic.jump({ count = 1, on_jump = f })",
      "vim.diagnostic.jump({\n  float = false,\n  on_jump = f,\n})",
      "open({ float = true })",
    },
    {
      "vim.diagnostic.config jump.float",
      "vim.diagnostic.config({\n  jump = { float = true },\n})",
      "vim.diagnostic.config({\n  jump = { on_jump = f },\n})",
      "vim.diagnostic.config({ float = { border = b } })",
      "setup({ jump = { float = true } })",
    },
    {
      "nvim_set_decoration_provider on_line",
      "vim.api.nvim_set_decoration_provider(ns, {\n  on_line = f,\n})",
      "vim.api.nvim_set_decoration_provider(ns, {\n  on_range = f,\n})",
      "spawn({ on_line = f })",
    },
    {
      "vim.keymap buffer",
      "vim.keymap.set('n', 'q', f, { buffer = buf })",
      "vim.keymap.set('n', 'q', f, { buf = buf })",
      "map('n', 'q', f, { buffer = buf })",
      "vim.keymap.set('n', 'q', function()\n  open({ buffer = buf })\nend)",
      "if vim.fn.has('nvim-0.12') == 1 then\n  new()\nelse\n  vim.keymap.set('n', 'q', f, { buffer = buf })\nend",
    },
    {
      "vim.keymap buffer",
      "vim.keymap.set('n', 'q', function()\n  close()\nend, {\n  buffer = buf,\n})",
      "set(function()\nend, {\n  buffer = buf,\n})",
    },
    {
      "vim.keymap buffer",
      "vim.keymap.set('n', 'q', function()\n  close()\nend, { buffer = buf })",
      "vim.keymap.set(\n  'n',\n  'q',\n  wrap({\n    buffer = buf,\n  })\n)",
    },
    {
      "vim.hl.on_yank",
      "vim.hl.on_yank({ timeout = 200 })",
      "(vim.hl.hl_op or vim.hl.on_yank)()",
      "vim.hl.hl_op()",
    },
    { "vim.uri_encode", "vim.uri_encode(s)", "(vim.uri and vim.uri.encode or vim.uri_encode)(s)" },
    { "vim.uri_decode", "vim.uri_decode(s)", "vim.uri.decode(s)" },
    { "vim.uri_from_fname", "vim.uri_from_fname(s)", "require('lib.nvim.uri').from_fname(s)" },
    { "vim.uri_to_fname", "vim.uri_to_fname(s)", "vim.uri.to_fname(s)" },
    { "vim.uri_from_bufnr", "vim.uri_from_bufnr(0)", "vim.uri.from_buf(0)" },
    { "vim.uri_to_bufnr", "vim.uri_to_bufnr(s)", "vim.uri.to_buf(s)" },
    {
      "vim.F.if_nil",
      "vim.F.if_nil(a, b)",
      "(vim.nonnil or vim.F.if_nil)(a, b)",
      "vim.F.pack_len(a)",
    },
    { "vim.F.npcall", "vim.F.npcall(f)", "vim.npcall(f)" },
    { "vim.F.nil_wrap", "vim.F.nil_wrap(f)", "vim.npcall(f)" },
    { "vim.F.ok_or_nil", "vim.F.ok_or_nil(pcall(f))", "vim.F.unpack_len(t)" },
    {
      "vim.treesitter.get_captures_at_pos",
      "vim.treesitter.get_captures_at_pos(0, r, c)",
      "if vim.treesitter.get_captures then\n  new()\nelse\n  pcall(vim.treesitter.get_captures_at_pos, 0, r, c)\nend",
    },
    {
      "vim.lsp.util.character_offset",
      "vim.lsp.util.character_offset(0, r, c, enc)",
      "vim.str_utfindex(l, enc, c, false)",
    },
    {
      "nvim_win_set_width",
      "vim.api.nvim_win_set_width(0, 90)",
      "if vim.api.nvim_win_resize then\n  new()\nelse\n  vim.api.nvim_win_set_width(0, 90)\nend",
    },
    {
      "nvim_win_set_height",
      "pcall(vim.api.nvim_win_set_height, w, h)",
      "vim.api.nvim_win_set_config(w, c)",
    },
    {
      "nvim_*_autocmd buffer",
      "vim.api.nvim_create_autocmd('BufEnter', {\n  buffer = 0,\n})",
      "vim.api.nvim_create_autocmd('BufEnter', {\n  buf = 0,\n})",
      "vim.api.nvim_create_autocmd('BufEnter', {\n  callback = function()\n    open({\n      buffer = 0,\n    })\n  end,\n})",
    },
    {
      "BufModifiedSet",
      "vim.api.nvim_create_autocmd({ 'BufEnter', 'BufModifiedSet' }, {})",
      "if vim.fn.exists('##BufModifiedSet') == 1 then\n  vim.api.nvim_create_autocmd('BufModifiedSet', {})\nend",
      "assert(event ~= 'BufModifiedSet')",
      "-- vim.api.nvim_create_autocmd('BufModifiedSet', {})",
    },
    { "vim.fn.rpcnotify", "vim.fn.rpcnotify(0, 'e')", "vim.rpcnotify(0, 'e')" },
    { "vim.fn.rpcrequest", "vim.fn.rpcrequest(c, 'e')", "vim.rpcrequest(c, 'e')" },
  }
  as_nvim(13, function()
    local shown = {}
    for _, case in ipairs(examples) do
      local id = case[1]
      shown[id] = true
      local hits = dep.scan_lines(src(case[2]), { notes = true })
      eq(#hits == 1 and hits[1].id, id, "the deprecated form is found: " .. case[2])
      for i = 3, #case do
        eq(
          ids(dep.scan_lines(src(case[i]), { notes = true })),
          "",
          id .. " leaves alone: " .. case[i]
        )
      end
    end
    -- A rule added later with one of the special fields needs an example here.
    for _, rule in ipairs(require("lib.nvim.dev.deprecations.rules")) do
      if
        rule.needs
        or rule.guard
        or rule.within
        or rule.strings
        or vim.version.lt("0.11", rule.since)
      then
        ok(shown[rule.id], "an example for the rule " .. rule.id)
      end
    end
  end)

  -- Notes: 0.11 lacks the replacement, so nothing is asked for by default.
  as_nvim(12, function()
    local old = { "local d = vim.diff(a, b)", "vim.lsp.stop_client(1)" }
    eq(ids(dep.scan_lines(old)), "2:1:vim.lsp.stop_client", "a note is left out by default")
    local all = dep.scan_lines(old, { notes = true })
    eq(#all, 2, "opts.notes brings the note in")
    eq(all[1].note, true, "and it is marked")
    eq(all[2].note, nil, "a finding with a replacement on 0.11 is none")
    eq(
      dep.format(all[1]),
      "1:11 vim.diff -> vim.text.diff() (deprecated since 0.12, replacement needs 0.12)",
      "format() names the version the replacement needs"
    )
    local event = { "vim.api.nvim_create_autocmd('BufModifiedSet', {})" }
    eq(#dep.scan_lines(event, { notes = true }), 0, "0.12 does not know the event as deprecated")
    as_nvim(13, function()
      eq(#dep.scan_lines(event), 1, "a call the running Neovim dropped is more than a note")
    end)
    eq(
      ids(dep.scan_lines({
        "if vim.fn.has('nvim-0.11') == 1 then",
        "  local d = vim.diff(a, b)",
        "end",
      }, { notes = true })),
      "2:13:vim.diff",
      "a check for an older Neovim than the replacement needs is no guard"
    )
  end)
  as_nvim(11, function()
    eq(
      #dep.scan_lines({ "vim.diff(a, b)", "vim.lsp.stop_client(1)" }, { notes = true }),
      0,
      "on 0.11 the 0.12 rules are off"
    )
  end)

  -- `removed` against the running Neovim itself.
  for _, rule in ipairs(require("lib.nvim.dev.deprecations.rules")) do
    if rule.removed and rule.id:find("^vim%.") then
      local value = vim.tbl_get(_G, unpack(vim.split(rule.id, ".", { plain = true })))
      eq(
        value == nil,
        vim.fn.has("nvim-" .. rule.removed) == 1,
        "gone from " .. rule.removed .. " on: " .. rule.id
      )
    end
  end

  -- Buffer and root walk --------------------------------------------------
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "", "vim.lsp.get_active_clients()" })
  eq(ids(dep.scan_buffer(buf)), "2:1:vim.lsp.get_active_clients", "scan_buffer reads the buffer")
  eq(#dep.scan_buffer(buf, { max_lines = 1 }), 0, "max_lines skips a long buffer")
  vim.api.nvim_buf_delete(buf, { force = true })

  local root = vim.fs.normalize(vim.fn.tempname())
  local function write(rel, lines)
    local path = root .. "/" .. rel
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    vim.fn.writefile(lines, path)
  end
  write("init.lua", { "vim.loop.now()" })
  write("lua/cfg/a.lua", { "local ok = true", "vim.tbl_flatten({})" })
  write("lua/cfg/clean.lua", { "vim.uv.now()" })
  write(".git/hooks/x.lua", { "vim.loop.now()" })
  write(".claude/worktrees/copy/init.lua", { "vim.loop.now()" })
  write("node_modules/pkg/x.lua", { "vim.loop.now()" })
  write("lua/@types/uv.lua", { "---@meta", "vim.loop = uv" })
  write("notes.txt", { "vim.loop.now()" })

  local all, truncated = dep.scan_roots({ root })
  ok(not truncated, "a small tree is not truncated")
  eq(#all, 2, "only *.lua, outside dot-dirs/node_modules, no ---@meta file")
  eq(all[1].file, root .. "/init.lua", "findings carry their file")
  eq(all[2].file, root .. "/lua/cfg/a.lua", "files are scanned in sorted order")
  eq(all[2].lnum, 2, "file findings carry their line")
  local _, cut = dep.scan_roots({ root }, { max_files = 1 })
  ok(cut, "max_files truncates the walk and says so")
  eq(#dep.scan_roots({ root .. "/init.lua" }), 1, "a root may be a single file")
  eq(#dep.scan_file(root .. "/lua/cfg/a.lua"), 1, "scan_file reads one file")
  eq(#dep.scan_file(root .. "/lua/@types/uv.lua"), 0, "a ---@meta file is not code")
  eq(#dep.scan_file(root .. "/lua/cfg/a.lua", { max_lines = 1 }), 0, "max_lines skips a long file")

  -- :checkhealth -------------------------------------------------------------
  local calls = {}
  local fake = {
    start = function(t)
      calls[#calls + 1] = "start " .. t
    end,
    ok = function(m)
      calls[#calls + 1] = "ok " .. m
    end,
    warn = function(m)
      calls[#calls + 1] = "warn " .. m
    end,
    info = function(m)
      calls[#calls + 1] = "info " .. m
    end,
    error = function(m)
      calls[#calls + 1] = "error " .. m
    end,
  }
  H.with_patched(vim, "health", fake, function()
    eq(dep.health({ root }), 2, "health() returns the number of findings")
    eq(calls[1], "start lib.nvim: deprecated API calls", "health() opens its section")
    ok(
      calls[2]:find("^warn .*init%.lua:1:1 vim%.loop %-> vim%.uv") ~= nil,
      "each finding is a warning"
    )
    calls = {}
    dep.health({ root }, { max_listed = 1 })
    eq(calls[#calls], "info ... and 1 more", "the listing is capped")
    calls = {}
    eq(dep.health({ root .. "/lua/cfg/clean.lua" }), 0, "a clean root counts zero")
    ok(calls[2]:find("^ok no deprecated calls") ~= nil, "a clean root reports ok")

    -- Notes: one info line per rule, not counted.
    as_nvim(12, function()
      local noted = root .. "/noted.lua"
      vim.fn.writefile({ "vim.diff(a, b)", "vim.diff(b, c)" }, noted)
      calls = {}
      eq(dep.health({ noted }), 0, "notes are not counted")
      eq(#calls, 3, "start, ok and one line for the rule")
      ok(
        calls[3]:find("^info vim%.diff %-> vim%.text%.diff%(%): 2 use%(s%), first .*noted%.lua:1 ")
          ~= nil,
        "the info line has the count and the first place: " .. calls[3]
      )
      calls = {}
      dep.health({ noted }, { notes = false })
      eq(#calls, 2, "opts.notes = false leaves them out")
      vim.fn.delete(noted)
    end)

    -- `:checkhealth lib` runs the section on the user's config.
    calls = {}
    local seen
    H.with_patched(dep, "health", function(roots)
      seen = roots
      return 0
    end, function()
      require("lib.health").check()
    end)
    eq(seen and seen[1], vim.fn.stdpath("config"), ":checkhealth lib scans stdpath('config')")
  end)

  -- BufWritePost watcher -----------------------------------------------------
  local file = root .. "/watched.lua"
  vim.fn.writefile({ "local x = 1" }, file)
  vim.cmd("silent edit " .. vim.fn.fnameescape(file))
  local wbuf = vim.api.nvim_get_current_buf()
  local got
  dep.watch({
    on_findings = function(f, b)
      got = { f = f, b = b }
    end,
  })
  vim.cmd("silent write")
  eq(got, nil, "a clean save stays silent")
  vim.api.nvim_buf_set_lines(wbuf, 0, -1, false, { "local x = vim.loop.now()" })
  vim.cmd("silent write")
  ok(got ~= nil, "a save with a deprecated call reports it")
  eq(got.b, wbuf, "on_findings gets the saved buffer")
  eq(ids(got.f), "1:11:vim.loop", "on_findings gets the findings")

  -- Default reporter: one warning naming the file and the location.
  dep.watch({ max_listed = 1 })
  local msg, level
  H.with_patched(vim, "notify", function(m, l)
    msg, level = m, l
  end, function()
    vim.api.nvim_buf_set_lines(wbuf, 0, -1, false, { "vim.loop.now()", "vim.loop.now()" })
    vim.cmd("silent write")
  end)
  eq(level, vim.log.levels.WARN, "the default reporter warns")
  ok(
    msg and msg:find("watched.lua: 2 deprecated call(s)", 1, true),
    "the warning names file and count"
  )
  ok(msg and msg:find("1:1 vim.loop -> vim.uv", 1, true), "the warning lists the location")
  ok(msg and msg:find("... and 1 more", 1, true), "the listing is capped at max_listed")

  dep.unwatch()
  msg = nil
  H.with_patched(vim, "notify", function(m)
    msg = m
  end, function()
    vim.cmd("silent write")
  end)
  eq(msg, nil, "unwatch() removes the watcher")

  vim.api.nvim_buf_delete(wbuf, { force = true })
  vim.fn.delete(root, "rf")

  -- lib.nvim's own tree is clean -------------------------------------------
  -- The watcher's own repo must not carry what it warns about (bare
  -- `vim.loop`, `nvim_buf_add_highlight`, ...). Rules newer than the running
  -- Neovim are inactive, so an older CI Neovim checks a subset.
  local spec_dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
  local lua_root = vim.fs.normalize(spec_dir .. "../lua")
  local own, own_truncated = dep.scan_roots({ lua_root })
  eq(own_truncated, false, "self-scan: the whole lua/ tree was walked")
  local listed = {}
  for _, f in ipairs(own) do
    listed[#listed + 1] = (f.file or "?"):sub(#lua_root + 2) .. ":" .. dep.format(f)
  end
  eq(table.concat(listed, "\n"), "", "self-scan: no deprecated calls in lib.nvim's own lua/")
end
