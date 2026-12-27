-- TESTS/fs_jsonl_read_error_spec.lua -- lib.nvim.fs.jsonl: a read that fails is not the end of the file

return function(H)
  local ok, eq = H.ok, H.eq
  local jsonl = require("lib.nvim.fs.jsonl")
  local uv = vim.uv or vim.loop

  local path = H.tmpfile(".jsonl")
  local f = assert(io.open(path, "wb"))
  -- the second block starts inside the second record
  f:write("1\n" .. ("2"):rep(70000) .. "\n3\n")
  f:close()

  local real, calls = uv.fs_read, 0
  local records, info
  H.with_patched(uv, "fs_read", function(...)
    calls = calls + 1
    if calls > 1 then
      return nil, "EIO: i/o error", "EIO"
    end
    return real(...)
  end, function()
    records, info = jsonl.read(path)
  end)
  os.remove(path)

  eq(#records, 1, "the record before the failure, and no part of the next one")
  ok(info.err ~= nil and info.err:find("EIO", 1, true) ~= nil, "info.err names the failure")
  eq(info.truncated, true, "the list is marked as cut short")
end
