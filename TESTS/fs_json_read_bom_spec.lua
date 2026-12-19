-- TESTS/fs_json_read_bom_spec.lua -- lib.nvim.fs.json.read strips a UTF-8 BOM before decoding

return function(H)
  local ok, eq = H.ok, H.eq
  local json = require("lib.nvim.fs.json")

  local path = vim.fn.tempname() .. ".json"
  local function put(bytes)
    local f = assert(io.open(path, "wb"))
    f:write(bytes)
    f:close()
  end

  put("\239\187\191" .. '{"a":1}')
  local data, err = json.read(path)
  ok(data ~= nil, "read: a file with a BOM decodes (" .. tostring(err) .. ")")
  eq(data and data.a, 1, "read: ... to the same value as without")

  put('{"a":2}')
  data = json.read(path)
  eq(data and data.a, 2, "read: a file without a BOM is unchanged")

  os.remove(path)
end
