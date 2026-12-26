-- TESTS/health_optional_spec.lua -- `:checkhealth lib`, optional plugins: one line each, a missing one
-- is information only, and asking does not load a plugin lazy.nvim has not loaded yet.

return function(H)
  local eq, ok = H.eq, H.ok

  local REPOS = {
    fidget = "fidget.nvim",
    images = "images.nvim",
    snacks = "snacks.nvim",
    image = "image.nvim",
    docmap = "docmap.nvim",
    ["runtime-analysis"] = "runtime-analysis.nvim",
    ["mason-registry"] = "mason.nvim",
    ["neo-tree"] = "neo-tree.nvim",
    ["nvim-tree"] = "nvim-tree.lua",
    oil = "oil.nvim",
    noice = "noice.nvim",
    ["nvim-treesitter"] = "nvim-treesitter",
    ["nvim-web-devicons"] = "nvim-web-devicons",
    data = "data.nvim",
    pickers = "pickers.nvim",
  }

  local lines = {}
  local kinds = { "start", "ok", "warn", "error", "info" }
  local saved_health, saved_loaded, saved_preload = {}, {}, {}
  local saved_lazy = package.loaded["lazy.core.config"]
  local saved_rtp = vim.o.runtimepath
  local dir = vim.fs.normalize(vim.fn.tempname())
  local loaded_by_check = {}

  for _, kind in ipairs(kinds) do
    saved_health[kind] = vim.health[kind]
    vim.health[kind] = function(msg)
      lines[#lines + 1] = { kind = kind, msg = tostring(msg) }
    end
  end
  for mod in pairs(REPOS) do
    saved_loaded[mod], saved_preload[mod] = package.loaded[mod], package.preload[mod]
    package.loaded[mod], package.preload[mod] = nil, nil
  end
  package.loaded["lib.health"] = nil

  local function report()
    lines = {}
    require("lib.health").check_optional()
    local by_repo, count = {}, 0
    for _, line in ipairs(lines) do
      if line.kind ~= "start" then
        count = count + 1
        by_repo[line.msg:match("^(%S+)")] = line
      end
    end
    return by_repo, count
  end

  local done, err = pcall(function()
    -- nothing installed: only this repository on the runtimepath
    local here = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))
    vim.o.runtimepath = here
    package.loaded["lazy.core.config"] = nil
    local by_repo, count = report()
    eq(count, vim.tbl_count(REPOS), "one line per optional plugin")
    for _, repo in pairs(REPOS) do
      local line = by_repo[repo]
      ok(line ~= nil, repo .. " has a line")
      eq(line.kind, "info", repo .. ": a missing plugin is information")
      ok(line.msg:find("not installed (optional)", 1, true) ~= nil, repo .. ": says so")
    end

    -- listed by lazy.nvim, not loaded: found, and still not loaded afterwards
    vim.fn.mkdir(dir, "p")
    local plugins = {}
    for mod, repo in pairs(REPOS) do
      plugins[repo] = { name = repo, dir = dir, _ = {} }
      package.preload[mod] = function()
        loaded_by_check[#loaded_by_check + 1] = mod
        return {}
      end
    end
    package.loaded["lazy.core.config"] = { plugins = plugins }
    by_repo = report()
    for _, repo in pairs(REPOS) do
      eq(by_repo[repo].kind, "ok", repo .. ": found through lazy.nvim's list")
    end
    eq(table.concat(loaded_by_check, ", "), "", "the check loads none of them")
  end)

  for _, kind in ipairs(kinds) do
    vim.health[kind] = saved_health[kind]
  end
  for mod in pairs(REPOS) do
    package.loaded[mod], package.preload[mod] = saved_loaded[mod], saved_preload[mod]
  end
  package.loaded["lazy.core.config"] = saved_lazy
  package.loaded["lib.health"] = nil
  vim.o.runtimepath = saved_rtp
  vim.fn.delete(dir, "rf")
  if not done then
    error(err, 0)
  end
end
