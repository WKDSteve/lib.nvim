-- TESTS/pick_auto_spec.lua — lib.nvim.pick.auto: the order of a plugin set to "auto", with the engine the registered
-- provider names in front; and that nothing is loaded to find it out.

return function(H)
  local eq = H.eq
  local pick = require("lib.nvim.pick")

  local ORDER = { "telescope", "fzf-lua" }

  ---@param order string[]
  local function joined(order)
    return table.concat(order, " ")
  end

  --- `pick.auto` with a provider "spec-auto" that is `provider`; how many messages it gave.
  ---@param provider table|nil
  ---@param order string[]
  ---@param opts? table
  local function auto(provider, order, opts)
    local off = provider and pick.register("spec-auto", provider) or nil
    local real, said = vim.notify, 0
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.notify = function()
      said = said + 1
    end
    local fine, got = pcall(pick.auto, order, opts)
    vim.wait(20)
    vim.notify = real
    if off then
      off()
    end
    assert(fine, got)
    eq(said, 0, "auto: not a word")
    return got
  end

  local function says(name)
    return {
      engine = function()
        return name
      end,
    }
  end

  -- a pickers.nvim that could be required, to see that it is not
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/lua/pickers", "p")
  vim.fn.writefile({ "return {}" }, dir .. "/lua/pickers/init.lua")
  vim.fn.writefile({ "return {}" }, dir .. "/lua/pickers/pick_provider.lua")
  vim.opt.runtimepath:append(dir)
  local function loaded_of_pickers()
    local names = {}
    for name in pairs(package.loaded) do
      if name == "pickers" or name:match("^pickers%.") then
        names[#names + 1] = name
      end
    end
    return #names
  end
  local before = loaded_of_pickers()

  -- ── nobody to ask ───────────────────────────────────────────────────────────
  do
    local order = vim.list_slice(ORDER)
    local got = auto(nil, order)
    eq(joined(got), "telescope fzf-lua", "no provider: the order of the plugin")
    eq(got ~= order, true, "... as a list of its own")
    eq(loaded_of_pickers(), before, "pickers.nvim is not loaded to find out")
  end

  -- ── the chosen engine goes first ────────────────────────────────────────────
  do
    local order = vim.list_slice(ORDER)
    eq(
      joined(auto(says("snacks"), order)),
      "snacks telescope fzf-lua",
      "one the order does not name is added"
    )
    eq(joined(order), "telescope fzf-lua", "the order of the caller is not changed")
    eq(
      joined(auto(says("fzf-lua"), order)),
      "fzf-lua telescope",
      "one it names moves to the front, once"
    )
    eq(joined(auto(says("telescope"), order)), "telescope fzf-lua", "the first stays first")
    eq(joined(auto(says("native"), {})), "native", "an empty order")
    eq(loaded_of_pickers(), before, "pickers.nvim is not loaded with a provider either")
  end

  -- ── only names of the order ─────────────────────────────────────────────────
  do
    local listed = { listed = true }
    eq(
      joined(auto(says("snacks"), ORDER, listed)),
      "telescope fzf-lua",
      "listed: an engine of no adapter is left out"
    )
    eq(
      joined(auto(says("fzf-lua"), ORDER, listed)),
      "fzf-lua telescope",
      "listed: one of the order goes first"
    )
    eq(
      joined(auto(says("fzf-lua"), ORDER, { listed = false })),
      "fzf-lua telescope",
      "listed = false: as without"
    )
  end

  -- ── no answer ───────────────────────────────────────────────────────────────
  for what, provider in pairs({
    ["a provider without engine() (an older pickers.nvim)"] = { select = function() end },
    ["engine that is no function"] = { engine = "snacks" },
    ['nil (pickers.nvim is on "auto")'] = says(nil),
    ["a number"] = says(3),
    ["a table"] = says({ "snacks" }),
    ["a name lib.nvim.pick does not know"] = says("fzf"),
    ["an engine() that raises"] = {
      engine = function()
        error("no config", 0)
      end,
    },
  }) do
    eq(joined(auto(provider, ORDER)), "telescope fzf-lua", what .. ": the order as it is")
  end

  -- only the provider that answers is asked
  do
    local off = pick.register("spec-first", says("snacks"))
    eq(
      joined(auto({}, ORDER)),
      "telescope fzf-lua",
      "the one registered last has no engine(): no other one is asked"
    )
    off()
  end

  vim.opt.runtimepath:remove(dir)
  vim.fn.delete(dir, "rf")
end
