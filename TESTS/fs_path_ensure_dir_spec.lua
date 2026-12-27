-- TESTS/fs_path_ensure_dir_spec.lua -- lib.nvim.fs.path.ensure_dir: a file is no folder

return function(H)
  local ok, eq = H.ok, H.eq
  local ensure_dir = require("lib.nvim.fs.path").ensure_dir

  local file = H.tmpfile()
  assert(io.open(file, "wb")):close()

  local done, err = ensure_dir(file .. "/new.txt")
  eq(done, false, "the parent is a file")
  ok(
    type(err) == "string" and err:find("not a directory", 1, true) ~= nil,
    "and the message says so"
  )
  eq(ensure_dir(file), true, "the folder that holds the file is one")
  os.remove(file)
end
