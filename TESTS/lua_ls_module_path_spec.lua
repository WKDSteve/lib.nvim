-- TESTS/lua_ls_module_path_spec.lua — lib.nvim.lua_ls.get_module_path: which `/lua/` of a path is the module root

return function(H)
  local module_path = require("lib.nvim.lua_ls.get_module_path")
  local base = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(base .. "/lua/proj/.git", "p")
  vim.fn.mkdir(base .. "/lua/plain/lua", "p")
  vim.fn.mkdir(base .. "/lib/.git", "p")

  H.eq(module_path(base .. "/lua/proj/lua/x/init.lua"), "x", "a project below a folder called lua")
  H.eq(
    module_path(base .. "/lib/lua/lib/lua/strings/case.lua"),
    "lib.lua.strings.case",
    "a module folder called lua"
  )
  H.eq(module_path("C:\\p\\lua\\a\\b.lua"), "a.b", "one /lua/: nothing to decide")
  H.eq(module_path(base .. "/x.lua"), nil, "no /lua/")

  local file = base .. "/lua/plain/lua/y.lua"
  H.eq(module_path(file), "plain.lua.y", "neither root is known: the first one")
  local rtp = vim.o.runtimepath
  vim.opt.runtimepath:append(base .. "/lua/plain")
  local got = module_path(file)
  vim.o.runtimepath = rtp
  vim.fn.delete(base, "rf")
  H.eq(got, "y", "a folder on the runtimepath is a root")
end
