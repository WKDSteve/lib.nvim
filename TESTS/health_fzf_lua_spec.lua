-- TESTS/health_fzf_lua_spec.lua -- `:checkhealth lib`, fzf-lua: a checkout older than the oldest state that brings a
-- list back is named, one without git is not guessed about, and none says nothing.

return function(H)
  local eq = H.eq

  local lines = {}
  local saved_health = {}
  local saved_lazy = package.loaded["lazy.core.config"]
  local dir = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(dir .. "/.git", "p")

  for _, kind in ipairs({ "start", "ok", "warn", "error", "info" }) do
    saved_health[kind] = vim.health[kind]
    vim.health[kind] = function()
      lines[#lines + 1] = kind
    end
  end
  package.loaded["lib.health"] = nil

  local function report(plugin_dir, code, stdout)
    lines = {}
    package.loaded["lazy.core.config"] = { plugins = { ["fzf-lua"] = { dir = plugin_dir } } }
    H.with_patched(require("lib.nvim.git"), "run", function()
      return { ok = code == 0, code = code, stdout = stdout }
    end, function()
      require("lib.health").check_fzf_lua()
    end)
    return table.concat(lines, " ")
  end

  local done, err = pcall(function()
    eq(report(dir, 0, "1782624012\n"), "start warn", "older than the known state")
    eq(report(dir, 0, "1782624013\n"), "start ok", "the known state itself")
    eq(report(dir, 128, ""), "start info", "git cannot say")
    vim.fn.delete(dir .. "/.git", "d")
    eq(report(dir, 0, "1\n"), "start info", "not a checkout: git is not asked")
    eq(report(dir .. "/gone", 0, "1\n"), "", "no fzf-lua, no section")
  end)

  for kind, fn in pairs(saved_health) do
    vim.health[kind] = fn
  end
  package.loaded["lazy.core.config"] = saved_lazy
  package.loaded["lib.health"] = nil
  vim.fn.delete(dir, "rf")
  if not done then
    error(err, 0)
  end
end
