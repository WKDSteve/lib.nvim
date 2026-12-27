-- TESTS/git_relative_path_nul_spec.lua — relative_path reads `ls-files -z`: a name comes back byte for byte
--
-- git is a stand-in: it answers what git 2.x prints for a tracked name with blanks or a quote, with and
-- without `-z` (without it the name is C-quoted). No process is started.

return function(H)
  local git = require("lib.nvim.git")
  local name = "modname"
  local real = package.loaded["lib.nvim.cross.run_argv"]

  local function answer(z_out, plain_out)
    package.loaded["lib.nvim.cross.run_argv"] = {
      run_blocking_captured = function(argv)
        if vim.tbl_contains(argv, "-z") then
          return true, z_out
        end
        return true, plain_out
      end,
    }
    local ok, got = pcall(git.relative_path, name)
    package.loaded["lib.nvim.cross.run_argv"] = real
    assert(ok, got)
    return got
  end

  H.eq(
    answer('sub/say "hi".md\0', '"sub/say \\"hi\\".md"\n'),
    'sub/say "hi".md',
    "a quote in the name is not escaped"
  )
  H.eq(answer(" lead.md\0", " lead.md\n"), " lead.md", "a leading blank belongs to the name")
  H.eq(answer("tail.md \0", "tail.md \n"), "tail.md ", "so does a trailing one")
  H.eq(
    answer("a.md\0b.md\0", "a.md\nb.md\n"),
    "a.md\nb.md",
    "a folder: one name per line, as before"
  )
  H.eq(answer("", ""), nil, "nothing tracked")
end
