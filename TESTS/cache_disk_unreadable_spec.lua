-- TESTS/cache_disk_unreadable_spec.lua -- lib.nvim.cache.disk: a file that can not be read is not written over.

-- luacheck: globals io
return function(H)
  local eq, ok = H.eq, H.ok
  local disk = require("lib.nvim.cache.disk")

  local opts = { dir = vim.fn.tempname() .. "_unreadable" }
  ok((disk.save("state", { kept = true }, opts)), "setup: saved")
  local path = opts.dir .. "/state.json"

  -- the read fails as with a sharing violation or a permission hiccup; writing would work
  local real_open = io.open
  ---@diagnostic disable-next-line: duplicate-set-field
  io.open = function(name, mode)
    if name == path and mode == "rb" then
      return nil, "permission denied"
    end
    return real_open(name, mode)
  end

  local ran, err = pcall(function()
    local data, load_err = disk.load("state", opts)
    eq(data, nil, "load: no data")
    ok(tostring(load_err):match("^read failed") ~= nil, "load: says why")

    local saved, save_err = disk.save("state", {}, opts)
    eq(saved, false, "save: refused while the file can not be read")
    ok(tostring(save_err):find("refusing to overwrite", 1, true) ~= nil, "save: says why")
  end)
  io.open = real_open
  assert(ran, err)

  eq(disk.load("state", opts).kept, true, "the old content is still there")
  ok((disk.save("state", { kept = false }, opts)), "save: works once it reads again")
  disk.clear("state", opts)
end
