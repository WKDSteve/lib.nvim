-- TESTS/fs_scan_cached_cwd_spec.lua -- lib.nvim.fs.scan_cached: a relative root after a change of folder

return function(H)
  local eq = H.eq
  local scan = require("lib.nvim.fs.scan_cached").scan

  local base = vim.fn.tempname()
  for _, name in ipairs({ "a", "b" }) do
    vim.fn.mkdir(base .. "/" .. name, "p")
    assert(io.open(base .. "/" .. name .. "/in_" .. name, "wb")):close()
  end

  local before = vim.fn.getcwd()
  local ran, err = pcall(function()
    vim.api.nvim_set_current_dir(base .. "/a")
    eq(table.concat(scan("."), ","), "./in_a", "the folder of the first scan")
    vim.api.nvim_set_current_dir(base .. "/b")
    eq(table.concat(scan("."), ","), "./in_b", "not the answer of the folder before")
  end)
  vim.api.nvim_set_current_dir(before)
  vim.fn.delete(base, "rf")
  if not ran then
    error(err, 0)
  end
end
