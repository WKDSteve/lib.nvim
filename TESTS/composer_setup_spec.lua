-- TESTS/composer_setup_spec.lua — setup() changes only the section it is given.

return function(H)
  local eq = H.eq
  local composer = require("lib.nvim.bindings.usercmd.composer")
  local registry = require("lib.nvim.bindings.usercmd.composer.registry")
  local help = require("lib.nvim.bindings.usercmd.composer.help")

  local before_docs, before_enable = vim.deepcopy(registry.docs), help.cfg.enable

  local function docs(what)
    eq(registry.docs.path, "docs/OTHER.md", what .. ": the path stays")
    eq(registry.docs.mode, "section", what .. ": the mode stays")
  end

  composer.setup({ docs = { path = "docs/OTHER.md", mode = "section" } })
  composer.setup({ help = { enable = true } })
  docs("setup with help only")
  composer.setup({})
  docs("setup({})")
  composer.setup()
  docs("setup()")
  eq(help.cfg.enable, true, "and the help setting stays without `help`")

  composer.setup({ docs = {} })
  eq(registry.docs.path, "docs/BINDINGS/Usercmds.md", "docs = {}: the built-in path")
  eq(registry.docs.mode, "replace", "docs = {}: the built-in mode")
  eq(help.cfg.enable, true, "a docs call leaves the help alone")

  registry.docs, help.cfg.enable = before_docs, before_enable
end
