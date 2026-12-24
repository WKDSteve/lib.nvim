-- TESTS/fs_jsonl_spec.lua — lib.nvim.fs.jsonl: bounded, tolerant reading of JSONL

return function(H)
  local ok, eq = H.ok, H.eq
  local jsonl = require("lib.nvim.fs.jsonl")

  local paths = {}
  local function put(bytes)
    local path = vim.fn.tempname() .. ".jsonl"
    local f = assert(io.open(path, "wb"))
    f:write(bytes)
    f:close()
    paths[#paths + 1] = path
    return path
  end

  local records, info = jsonl.read(put(""))
  eq(#records, 0, "empty file: no records")
  eq(info.skipped, 0, "empty file: nothing skipped")
  eq(info.err, nil, "empty file: no error")
  eq(info.truncated, false, "empty file: not truncated")

  records, info = jsonl.read(vim.fn.tempname() .. "-missing.jsonl")
  eq(#records, 0, "missing file: no records")
  ok(
    info.err ~= nil and info.err:find("not found", 1, true) ~= nil,
    "missing file: info.err says so"
  )

  local _, dir_info = jsonl.read(vim.fn.getcwd())
  ok(
    dir_info.err ~= nil and dir_info.err:find("not a regular file", 1, true) ~= nil,
    "a directory is refused"
  )

  records, info = jsonl.read(put('{"a":1}\n{"a":\n{"a":3}\n'))
  eq(#records, 2, "broken line in the middle: the others are read")
  eq(records[2].a, 3, "... in order")
  eq(info.skipped, 1, "... and the broken one is counted, not thrown")

  records, info = jsonl.read(put('{"a":1}\n{"a":2}'))
  eq(#records, 2, "last line without a line ending is read")
  eq(info.skipped, 0, "... and is not a skip")

  records = jsonl.read(put('{"a":1}\r\n\r\n   \n{"a":2}\r\n'))
  eq(#records, 2, "CRLF and blank lines")

  records, info = jsonl.read(put("\239\187\191" .. '{"a":1}\n{"a":2}\n'))
  eq(#records, 2, "BOM in the first line: both records read")
  eq(info.skipped, 0, "... and nothing skipped")

  -- max_lines
  records, info = jsonl.read(put('{"n":1}\n{"n":2}\n{"n":3}\n'), { max_lines = 2 })
  eq(#records, 2, "max_lines: stops at the limit")
  eq(info.truncated, true, "max_lines: truncated when more would follow")
  records, info = jsonl.read(put('{"n":1}\n{"n":2}\n'), { max_lines = 2 })
  eq(#records, 2, "max_lines: exactly the limit")
  eq(info.truncated, false, "max_lines: not truncated when nothing follows")

  -- max_bytes: the line cut by the limit is dropped
  local text = '{"n":1}\n{"n":2}\n{"n":3}\n'
  records, info = jsonl.read(put(text), { max_bytes = 12 })
  eq(#records, 1, "max_bytes: only whole lines inside the limit")
  eq(info.truncated, true, "max_bytes: truncated")
  eq(info.bytes, 12, "max_bytes: bytes read")
  records, info = jsonl.read(put(text), { max_bytes = #text })
  eq(#records, 3, "max_bytes: a file exactly at the limit is read whole")
  eq(info.truncated, false, "... and not truncated")

  -- max_line_bytes: a long line is skipped without being held, the rest still reads
  local long = '{"x":"' .. string.rep("a", 200000) .. '"}'
  records, info = jsonl.read(put('{"n":1}\n' .. long .. '\n{"n":2}\n'), { max_line_bytes = 1000 })
  eq(#records, 2, "max_line_bytes: the line over the limit is skipped, the others read")
  eq(info.skipped, 1, "... counted once")
  records, info = jsonl.read(put('{"n":1}\n' .. long), { max_line_bytes = 1000 })
  eq(#records, 1, "max_line_bytes: a long last line without an ending")
  eq(info.skipped, 1, "... is counted once")

  -- luanil
  records = jsonl.read(put('{"a":null,"b":1}\n'), { luanil = true })
  eq(records[1].a, nil, "luanil: null becomes nil")
  records = jsonl.read(put('{"a":null,"b":1}\n'))
  eq(records[1].a, vim.NIL, "without luanil: null is vim.NIL")

  -- a file bigger than one read block
  local lines = {}
  for i = 1, 20000 do
    lines[i] = '{"i":' .. i .. "}"
  end
  records, info = jsonl.read(put(table.concat(lines, "\n") .. "\n"))
  eq(#records, 20000, "a file over several blocks: every record, none cut at a block edge")
  eq(records[20000].i, 20000, "... in order")
  eq(info.skipped, 0, "... nothing skipped")

  -- one line over many blocks: put together once, not once per block (that copied gigabytes: 24 MB took all
  -- memory). Counted in strings and not in seconds, which a loaded machine stretches.
  local big = put('{"t":"' .. ("x"):rep(8 * 1024 * 1024) .. '"}\n{"n":2}\n')
  collectgarbage("collect")
  collectgarbage("stop")
  local before = collectgarbage("count")
  records = jsonl.read(big)
  local used_mb = (collectgarbage("count") - before) / 1024
  collectgarbage("restart")
  eq(#records, 2, "a line over many blocks: read, and the one after it")
  eq(#records[1].t, 8 * 1024 * 1024, "... whole")
  ok(used_mb < 100, ("... without copying it per block (%d MB)"):format(used_mb))
  records, info = jsonl.read(big, { max_line_bytes = 1024 })
  eq(#records, 1, "... with max_line_bytes: dropped")
  eq(info.skipped, 1, "... and counted once")
  records, info = jsonl.read(big, { max_bytes = 100000 })
  eq(#records, 0, "... cut by max_bytes: no line")
  eq(info.truncated, true, "... and said so")

  -- iter
  local next_record, iinfo = jsonl.iter(put('{"n":1}\nbroken\n{"n":2}\n'))
  eq(next_record().n, 1, "iter: first record")
  eq(next_record().n, 2, "iter: the broken line is passed over")
  eq(next_record(), nil, "iter: nil at the end")
  eq(iinfo.skipped, 1, "iter: info is filled while iterating")
  iinfo.close()
  iinfo.close()

  for _, path in ipairs(paths) do
    os.remove(path)
  end
end
