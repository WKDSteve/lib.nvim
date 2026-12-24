-- TESTS/fs_real_names_spec.lua -- the places that read a buffer name, the cwd, a directory entry or
-- the output of rg: `$NAME` in it is part of the name. `vim.fs.normalize` made another file of it, so
-- a search hit opened the wrong file and a project below "$NAME" got the root of the project "val".
--
-- Both `$LIB_REAL_SPEC` and `val`, its value, exist side by side; each check names the first one.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv
  local VAR = "$LIB_REAL_SPEC"

  local function write(path, text)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local fd = assert(io.open(path, "wb"))
    fd:write(text)
    fd:close()
  end

  local cwd = uv.cwd()
  local base = require("lib.nvim.fs.normkey")(vim.fs.dirname(vim.fn.tempname())) .. "/real_names"
  local real, other = base .. "/" .. VAR, base .. "/val"
  for _, dir in ipairs({ real, other }) do
    local name = vim.fs.basename(dir)
    write(dir .. "/.git/HEAD", name)
    write(dir .. "/a.rockspec", name)
    write(dir .. "/a.txt", name .. "\n")
    write(dir .. "/lua/lua/m.lua", ("return %q\n"):format(name))
    write(dir .. "/sub/deep/x.txt", name)
  end
  write(real .. "/old.lua", "vim.loop.now()\n")
  write(real .. "/only-here.cabal", "")

  ---@param name string
  ---@return integer
  local function buffer(name)
    local buf = vim.fn.bufadd(name)
    vim.fn.bufload(buf)
    return buf
  end

  local function checks()
    -- ── pick: a hit of rg ───────────────────────────────────────────────
    local hit = require("lib.nvim.pick.fallback")._parse_vimgrep(real .. "/a.txt:1:2:x")
    eq(hit.file, real .. "/a.txt", "pick: the file rg named")

    -- ── harvest ─────────────────────────────────────────────────────────
    local resolve = require("lib.nvim.harvest.scope").resolve
    local buf = buffer(real .. "/a.txt")
    eq(resolve("buffer", { bufnr = buf })[1].file, real .. "/a.txt", "harvest: buffer")
    local range = resolve("range", { bufnr = buf, line1 = 1, line2 = 1 })
    eq(range[1].file, real .. "/a.txt", "harvest: range")
    assert(uv.chdir(real))
    local in_cwd = resolve("cwd", { match = "^a%.txt$" })
    assert(uv.chdir(cwd))
    eq(#in_cwd, 1, "harvest: the cwd is found")
    eq(in_cwd[1].file, real .. "/a.txt", "harvest: file of the cwd")
    eq(in_cwd[1].lines[1], VAR, "harvest: and its text")
    -- typed: expanded, once
    local typed = resolve("path", { path = base .. "/" .. VAR .. "/a.txt" })
    eq(typed[1].file, other .. "/a.txt", "harvest: a typed $NAME is still a variable")
    vim.env.LIB_REAL_SPEC_TWICE = VAR
    typed = resolve("path", { path = base .. "/$LIB_REAL_SPEC_TWICE/a.txt" })
    vim.env.LIB_REAL_SPEC_TWICE = "~/val"
    H.with_patched(uv, "os_homedir", function()
      return base
    end, function()
      local at_home = resolve("path", { path = "$LIB_REAL_SPEC_TWICE/a.txt" })
      eq(at_home[1] and at_home[1].file, other .. "/a.txt", "harvest: a variable with ~/ in it")
    end)
    vim.env.LIB_REAL_SPEC_TWICE = nil
    eq(typed[1] and typed[1].file, real .. "/a.txt", "harvest: but its value is a name")

    -- ── root finders ────────────────────────────────────────────────────
    local find_upward_dir = require("lib.nvim.fs.find_upward_dir")
    local find_root = require("lib.nvim.fs.find_root")
    local deep = real .. "/sub/deep"
    eq(find_upward_dir({ ".git" }, deep), real, "find_upward_dir: by name")
    eq(find_upward_dir({ "*.rockspec" }, deep), real, "find_upward_dir: by glob")
    eq(find_upward_dir({ "*.cabal" }, deep), real, "find_upward_dir: a file only $NAME has")
    eq(find_upward_dir({ ".git" }, deep, { stop = real }), nil, "find_upward_dir: stop is excluded")
    eq(find_upward_dir({ "no-such-marker-*" }, deep), nil, "find_upward_dir: ends at the root")
    for label, opts in pairs({
      plain = { markers = { ".git" } },
      glob = { markers = { "*.rockspec" } },
      glob_chain = { markers = { "*.cabal" }, cache_chain = true },
      chain = { markers = { ".git" }, cache_chain = true },
      skip = { markers = { ".git" }, skip_dirs = { "deep" } },
      skip_chain = { markers = { ".git" }, skip_dirs = { "deep" }, cache_chain = true },
    }) do
      eq(find_root(opts).find(deep .. "/x.txt"), real, "find_root: " .. label)
    end
    H.with_patched(uv, "os_homedir", function()
      return base
    end, function()
      eq(find_upward_dir({ ".git" }, "~/val/sub"), other, "find_upward_dir: ~/ is the home folder")
    end)

    local resolver = require("lib.nvim.fs.polymorphic_rootresolver")
    local by_marker = resolver({ include_stdpath_config = false })
    eq(by_marker(deep .. "/x.txt"), real, "polymorphic_rootresolver: file name")
    eq(by_marker(buffer(deep .. "/x.txt")), real, "polymorphic_rootresolver: buffer")
    local given
    resolver({
      include_stdpath_config = false,
      resolve = function(dir)
        given = dir
        return dir
      end,
    })(deep .. "/x.txt")
    eq(given, deep, "polymorphic_rootresolver: the folder a resolve hook gets")

    -- ── the config folder ───────────────────────────────────────────────
    local config
    local stdpath_config_root = require("lib.nvim.fs.stdpath_config_root")
    H.with_patched(vim.fn, "stdpath", function()
      return config
    end, function()
      config = real
      eq(stdpath_config_root(real .. "/lua"), real, "stdpath_config_root: the config folder")
      eq(stdpath_config_root(other .. "/lua"), nil, "stdpath_config_root: not the other folder")
      if uv.fs_symlink(real, base .. "/link", { dir = true }) then
        config = base .. "/link"
        eq(stdpath_config_root(real .. "/lua"), real, "stdpath_config_root: behind a link")
      end
    end)

    -- ── lua_ls.get_module_path ──────────────────────────────────────────
    H.with_patched(vim.api, "nvim_list_runtime_paths", function()
      return { base .. "/rtp/lua/" .. VAR }
    end, function()
      eq(
        require("lib.nvim.lua_ls.get_module_path")(base .. "/rtp/lua/" .. VAR .. "/lua/m.lua"),
        "m",
        "get_module_path: a runtimepath folder"
      )
    end)

    -- ── dev ─────────────────────────────────────────────────────────────
    local reload = require("lib.nvim.dev.reload")
    local reloaded = {}
    H.with_patched(reload, "module", function(name)
      reloaded[#reloaded + 1] = name
    end, function()
      -- `lua_dir` is configured: the variable in it is resolved, the buffer's name is not
      reload.watch({ lua_dir = base .. "/" .. VAR .. "/lua", group = "lib_real_names_spec" })
      for _, dir in ipairs({ real, other }) do
        vim.api.nvim_exec_autocmds("BufWritePost", {
          group = "lib_real_names_spec",
          buffer = buffer(dir .. "/lua/lua/m.lua"),
        })
      end
    end)
    vim.api.nvim_del_augroup_by_name("lib_real_names_spec")
    eq(#reloaded, 1, "dev.reload: only the file below lua_dir")

    local found = require("lib.nvim.dev.deprecations").scan_roots({ real })
    eq(found[1] and found[1].file, real .. "/old.lua", "dev.deprecations: the root itself")

    -- ── deps.project ────────────────────────────────────────────────────
    eq(require("lib.nvim.deps.project").count(real, {}).root, real, "deps.project: the root")

    -- ── copy_image_to_clipboard: no image, so nothing is started ────────
    local message
    require("lib.nvim.cross.copy_image_to_clipboard").copy(real .. "/a.txt", function(_, err)
      message = err
    end)
    ok(
      vim.wait(2000, function()
        return message ~= nil
      end, 5),
      "copy_image_to_clipboard: answers"
    )
    ok(message:find(real .. "/a.txt", 1, true), "copy_image_to_clipboard: the file: " .. message)

    -- ── require.dir: the config folder is listed, not its namesake ──────
    write(real .. "/lua/lib_real_mods/only_real.lua", "return {}")
    write(other .. "/lua/lib_real_mods/only_other.lua", "return {}")
    local loaded = {}
    for _, name in ipairs({ "only_real", "only_other" }) do
      package.preload["lib_real_mods." .. name] = function()
        loaded[#loaded + 1] = name
        return {}
      end
    end
    H.with_patched(vim.fn, "stdpath", function()
      return real
    end, function()
      require("lib.nvim.require").dir("lib_real_mods", "")
    end)
    for _, name in ipairs({ "only_real", "only_other" }) do
      package.preload["lib_real_mods." .. name] = nil
      package.loaded["lib_real_mods." .. name] = nil
    end
    eq(table.concat(loaded, " "), "only_real", "require.dir: the modules of the config folder")

    -- ── patterns.detect: the walked folder ──────────────────────────────
    write(real .. "/detect/lua/only_real.lua", "return 1\n")
    write(real .. "/detect/TESTS/skipped.lua", "return 1\n")
    write(other .. "/detect/lua/only_other.lua", "return 1\n")
    local detect = require("lib.nvim.patterns.detect")
    local scanned = {}
    H.with_patched(detect, "scan_file", function(path)
      scanned[#scanned + 1] = path
      return {}
    end, function()
      detect.scan(real .. "/detect")
    end)
    eq(table.concat(scanned, " "), real .. "/detect/lua/only_real.lua", "patterns.detect: the root")

    -- ── dev scanners over sibling repos ─────────────────────────────────
    local helper = table.concat({
      "local function helper(x, y)",
      "  local total = x + y",
      "  if total > 10 then",
      "    return total * 2",
      "  end",
      "  return total",
      "end",
      "local last_sent_at = 0",
      "local pending_timer = nil",
      "local function push(t)",
      "  if t - last_sent_at >= 150 then last_sent_at = t return end",
      "  if pending_timer then pending_timer:stop() end",
      "  pending_timer = (vim.uv or vim.loop).new_timer()",
      "  pending_timer:start(150, 0, function() end)",
      "end",
      "local t0 = vim.uv.hrtime()",
      "local say = vim.notify",
    }, "\n")
    local repos = real .. "/repos"
    write(repos .. "/one.nvim/lua/one.lua", helper)
    write(repos .. "/two.nvim/lua/two.lua", helper)
    write(repos .. "/two.nvim/lua/TESTS/t.lua", helper)

    ---@return string  the files a scanner reported, sorted, each once
    local function files_of(findings)
      local seen, out = {}, {}
      for _, f in ipairs(findings) do
        local name = f.repo .. "/" .. f.file
        if not seen[name] then
          seen[name] = true
          out[#out + 1] = name
        end
      end
      table.sort(out)
      return table.concat(out, " ")
    end
    local both = "one.nvim/lua/one.lua two.nvim/lua/two.lua"
    eq(files_of(require("lib.nvim.dev.handrolled_scan").scan(repos)), both, "handrolled_scan")
    eq(files_of(require("lib.nvim.dev.notify_scan").scan(repos)), both, "notify_scan")
    local groups = require("lib.nvim.dev.duplicates").scan(repos)
    eq(groups[1] and table.concat(groups[1].repos, " "), "one.nvim two.nvim", "duplicates")

    -- ── scans that used glob ────────────────────────────────────────────
    write(real .. "/audit/lua/a.lua", 'vim.api.nvim_create_user_command("RealOnly", f, {})\n')
    write(other .. "/audit/lua/a.lua", 'vim.api.nvim_create_user_command("OtherOnly", f, {})\n')
    local sites = require("lib.nvim.dev.registration_audit").scan(real .. "/audit/", "usercmd")
    eq(#sites, 1, "registration_audit: one site")
    eq(sites[1].key, "RealOnly", "registration_audit: of the root itself")

    write(repos .. "/demo.nvim/lua/demo/menu.lua", 'entry("Real label")\n')
    local findings = require("lib.nvim.contextmenu.catalog.drift").check(repos, {
      { id = "demo.x", plugin = "demo", label = "Real label" },
    })
    eq(#findings, 0, "catalog drift: the text of the checkout itself")
  end

  vim.env.LIB_REAL_SPEC = "val"
  local passed, err = pcall(checks)
  vim.env.LIB_REAL_SPEC = nil
  vim.env.LIB_REAL_SPEC_TWICE = nil
  uv.chdir(cwd)
  vim.fn.delete(base, "rf")
  if not passed then
    error(err, 0)
  end
end
