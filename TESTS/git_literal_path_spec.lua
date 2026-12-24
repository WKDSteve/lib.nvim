-- TESTS/git_literal_path_spec.lua — is_tracked / relative_path take a file name, not a pathspec

return function(H)
  local git = require("lib.nvim.git")
  local here = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
  local F = dofile(here .. "git_fixture.lua")(H)

  local repo = F.init("-literal-path")
  local opts = { dir = repo }
  vim.fn.mkdir(repo .. "/sub", "p")
  F.write(repo .. "/sub/note1.md", "one\n")
  F.write(repo .. "/sub/note2.md", "two\n")
  F.write(repo .. "/sub/größe.md", "three\n")
  F.commit(repo, "base")
  F.write(repo .. "/sub/note[12].md", "untracked\n")

  H.eq(git.is_tracked("sub/note[12].md", opts), false, "is_tracked: not because note1.md is")
  H.eq(git.relative_path("sub/note[12].md", opts), nil, "relative_path: not the files it matches")
  H.eq(git.is_tracked("sub/note1.md", opts), true, "is_tracked: a tracked file")
  H.eq(git.is_tracked("sub", opts), true, "is_tracked: a folder with tracked files")
  H.eq(git.relative_path("note1.md", { dir = repo .. "/sub" }), "sub/note1.md", "relative_path")
  H.eq(
    git.relative_path("größe.md", { dir = repo .. "/sub" }),
    "sub/größe.md",
    "relative_path: an umlaut is not escaped"
  )

  F.git(repo, { "--literal-pathspecs", "add", "--", "sub/note[12].md" })
  H.eq(git.is_tracked("sub/note[12].md", opts), true, "is_tracked: once it is added")
  H.eq(git.relative_path("sub/note[12].md", opts), "sub/note[12].md", "relative_path: itself")

  -- a pathspec switch of the environment does not make git refuse the call
  vim.env.GIT_GLOB_PATHSPECS = "1"
  local tracked = git.is_tracked("sub/note1.md", opts)
  vim.env.GIT_GLOB_PATHSPECS = nil
  H.eq(tracked, true, "is_tracked: with GIT_GLOB_PATHSPECS set")
end
