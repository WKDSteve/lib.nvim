-- TESTS/expand_path_tilde_spec.lua — lib.nvim.cross.fs.expand_path: only `~` on its own (bare or before a
-- separator) is the home folder. `~other/x` and Word's lock file `~$doc.docx` are names, not the home.

return function(H)
  local eq = H.eq

  local expand_path = require("lib.nvim.cross.fs.expand_path")
  local home = (vim.uv or vim.loop).os_homedir()

  eq(expand_path("~other/x"), "~other/x", "~user is left as typed")
  eq(expand_path("~$doc.docx"), "~$doc.docx", "a lock file name is not the home folder")
  eq(expand_path("~"), home, "bare ~ still expands")
  eq(expand_path("~/x"), home .. "/x", "~/ still expands")
  if vim.fn.has("win32") == 1 then
    eq(expand_path("~\\x"), home .. "\\x", "~\\ expands on Windows")
  end
end
