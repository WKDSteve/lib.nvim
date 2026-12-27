-- TESTS/parser_policy_declined_spec.lua -- lib.nvim.treesitter.parser_policy keeps what another Neovim declined.
-- The disk cache, nvim-treesitter and the prompt are stand-ins.

return function(H)
  local eq = H.eq

  local names = {
    "lib.nvim.cache.disk",
    "lib.nvim.treesitter.parser_policy",
    "lib.nvim.ui.kit",
    "nvim-treesitter",
  }
  local saved = {}
  for _, name in ipairs(names) do
    saved[name] = package.loaded[name]
  end

  local file
  package.loaded["lib.nvim.cache.disk"] = {
    load = function()
      return vim.deepcopy(file), nil
    end,
    save = function(_, data)
      file = vim.deepcopy(data)
      return true
    end,
    clear = function()
      file = nil
      return true
    end,
  }
  package.loaded["nvim-treesitter"] = {
    get_installed = function()
      return {}
    end,
    get_available = function()
      return { "zzaa" }
    end,
  }
  local answered = false
  package.loaded["lib.nvim.ui.kit"] = {
    popup = function(spec)
      spec.on_select("Never for 'zzaa'")
      answered = true
    end,
  }
  package.loaded["lib.nvim.treesitter.parser_policy"] = nil

  local ran, err = pcall(function()
    local policy = require("lib.nvim.treesitter.parser_policy")
    file = { declined = { zzbb = true } } -- written by another instance after this one loaded
    policy.ensure("zzaa")
    vim.wait(1000, function()
      return answered
    end)
    eq(file.declined.zzaa, true, "this answer is saved")
    eq(file.declined.zzbb, true, "the other instance's answer is kept")
  end)

  for _, name in ipairs(names) do
    package.loaded[name] = saved[name]
  end
  assert(ran, err)
end
