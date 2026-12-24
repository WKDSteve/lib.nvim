-- TESTS/fs_path_repo_relative_spec.lua -- lib.nvim.fs.path.from_repo_relative: a path relative to
-- the repository root (or the cwd) becomes absolute, and nothing in its name is expanded.

return function(H)
  local eq = H.eq
  local git = require("lib.nvim.git")
  local resolve = require("lib.nvim.fs.path").from_repo_relative

  local function norm(path)
    return vim.fs.normalize(path, { expand_env = false })
  end

  local base = vim.fn.tempname()
  vim.fn.mkdir(base .. "/repo/sub", "p")
  base = norm(vim.uv.fs_realpath(base) or base)
  local repo, sub = base .. "/repo", base .. "/repo/sub"
  vim.env.LIB_REPO_RELATIVE = "other"

  local before, real_root = vim.fn.getcwd(), git.repo_root
  local root ---@type string|nil
  ---@diagnostic disable-next-line: duplicate-set-field
  git.repo_root = function()
    return root
  end
  vim.fn.chdir(sub)

  local done, err = pcall(function()
    for _, name in ipairs({
      "plain.txt",
      "with space.txt",
      "Bücher.txt",
      "~",
      "~x.txt",
      "~/a.txt",
      "$LIB_REPO_RELATIVE.txt",
      "a`b.txt",
    }) do
      for _, dir in ipairs({ repo, sub }) do
        vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. name), "p")
        vim.fn.writefile({}, dir .. "/" .. name)
      end
      root = nil
      eq(norm(resolve(name)), sub .. "/" .. name, ("%q below the cwd"):format(name))
      root = repo
      eq(norm(resolve(name)), repo .. "/" .. name, ("%q below the repository root"):format(name))
      eq(norm(resolve(sub .. "/" .. name)), sub .. "/" .. name, ("%q, absolute"):format(name))
      for _, dir in ipairs({ repo, sub }) do
        vim.fn.delete(dir .. "/" .. name)
      end
      eq(norm(resolve(name)), sub .. "/" .. name, ("%q, not there: below the cwd"):format(name))
      for _, dir in ipairs({ repo, sub }) do
        vim.fn.delete(dir .. "/~", "rf")
      end
    end
  end)

  vim.fn.chdir(before)
  git.repo_root = real_root
  vim.env.LIB_REPO_RELATIVE = nil
  vim.fn.delete(base, "rf")
  if not done then
    error(err, 0)
  end
end
