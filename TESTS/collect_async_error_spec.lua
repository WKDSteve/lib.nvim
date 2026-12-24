-- TESTS/collect_async_error_spec.lua — lib.nvim.fs.collect_recursive.collect_async: `on_done` fires exactly
-- once even when the walk raises (an `ignore` predicate with a bug), with the error in `errors`.

return function(H)
  local eq, ok = H.eq, H.ok

  local collect = require("lib.nvim.fs.collect_recursive")
  local root = vim.fn.tempname():gsub("\\", "/")
  vim.fn.mkdir(root, "p")
  vim.fn.writefile({ "x" }, root .. "/a.txt")

  local notify = vim.notify
  vim.notify = function() end
  local calls, errors = 0, nil
  collect.collect_async(root, {
    ignore = function()
      error("boom in ignore")
    end,
  }, function(_, errs)
    calls, errors = calls + 1, errs
  end)
  vim.wait(2000, function()
    return calls > 0
  end)
  vim.wait(100)
  vim.notify = notify

  eq(calls, 1, "on_done fires exactly once")
  ok(
    errors and table.concat(errors, "\n"):find("boom in ignore", 1, true),
    "the error is handed over"
  )

  vim.fn.delete(root, "rf")
end
