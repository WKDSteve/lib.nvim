-- TESTS/pick_engine_real_fzf_spec.lua -- the adapter of lib.nvim.pick.engines on the real fzf-lua, with real keys in an
-- embedded Neovim (support/pick_engine_real.lua). Skipped with a reason where the engine is not there.
-- Some forty lists, each a new terminal with a Neovim and an fzf in it: with all processors in use one start took up to
-- 25 s and the file 7 to 9 minutes (Windows).
-- @timeout file=900000
return function(H)
  local here = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
  dofile(here .. "support/pick_engine_real.lua")(H, "fzf-lua")
end
