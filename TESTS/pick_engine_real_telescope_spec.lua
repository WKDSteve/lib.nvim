-- TESTS/pick_engine_real_telescope_spec.lua -- the adapter of lib.nvim.pick.engines on the real telescope.nvim, with real keys in an
-- embedded Neovim (support/pick_engine_real.lua). Skipped with a reason where the engine is not there.
-- Some forty lists, one after the other, with a pause after each.
-- @timeout file=180000
return function(H)
  local here = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
  dofile(here .. "support/pick_engine_real.lua")(H, "telescope")
end
