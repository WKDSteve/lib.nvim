-- TESTS/collect_opts_spec.lua — lib.nvim.fs.collect_recursive leaves the caller's opts table alone: a reused
-- table must not carry `kind = "all"` into a later call (`gitignore = true` asserts `kind = "files"`).

return function(H)
  local eq = H.eq

  local collect = require("lib.nvim.fs.collect_recursive")
  local root = vim.fn.tempname():gsub("\\", "/")
  vim.fn.mkdir(root, "p")
  vim.fn.writefile({ "x" }, root .. "/a.txt")

  local opts = {}
  eq(#collect.collect(root, opts), 1, "the walk itself")
  eq(opts.kind, nil, "collect() does not write into opts")

  local async_opts, got = {}, nil
  collect.collect_async(root, async_opts, function(paths)
    got = paths
  end)
  vim.wait(2000, function()
    return got ~= nil
  end)
  eq(got and #got, 1, "the async walk itself")
  eq(async_opts.kind, nil, "collect_async() does not write into opts")

  vim.fn.delete(root, "rf")
end
