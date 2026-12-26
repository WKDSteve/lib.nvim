-- TESTS/logger_flush_spec.lua — flush adds only what the file does not hold.

return function(H)
  local eq, ok = H.eq, H.ok
  local L = require("lib.nvim.logger")

  L.set_enabled(true)
  L.set_level(nil)
  L.only_tags(nil)

  local function tmp(suffix)
    return vim.fs.normalize(H.tmpfile(suffix))
  end

  local function new(file, extra)
    return L.new(vim.tbl_extend("force", {
      name = "flushonce",
      file = file,
      capture = false,
      notify_level = "off",
      level = "trace",
    }, extra or {}))
  end

  -- How often each message stands in `file`; every line has to be whole JSON,
  -- except those named in `torn`.
  local function messages(file, torn)
    local out = {}
    if not vim.uv.fs_stat(file) then
      return out
    end
    for _, line in ipairs(H.read_lines(file)) do
      local decoded, rec = pcall(vim.json.decode, line)
      if decoded then
        out[#out + 1] = rec.msg
      else
        eq(line, torn, "only the torn line is not JSON")
      end
    end
    return out
  end

  local function same(file, want, what, torn)
    eq(table.concat(messages(file, torn), ","), want, what)
  end

  -- ----------------------------------------------------------------- once
  do
    local file = tmp("-once.jsonl")
    local log = new(file)
    log.info("a")
    log.info("b")
    eq(log.flush(), true, "flush: true when the file holds everything")
    eq(log.flush(), true, "flush: ...also the second time")
    same(file, "a,b", "flush appends nothing that is there")

    log.wrap(function()
      error("x")
    end, "w")()
    pcall(log.guard(function()
      error("y")
    end, "g"))
    pcall(log.assert, false, "z")
    eq(#messages(file), 5, "wrap, guard and assert add their own line only")
  end

  -- ------------------------------------------- what is not there is added
  do
    local file = tmp("-missing.jsonl")
    local other = tmp("-to.jsonl")
    local log = new(file)
    log.info("a")
    log.info("elsewhere", nil, { to = other })
    log.info("b")
    log.flush()
    log.flush()
    same(file, "a,b,elsewhere", "a `to` record reaches the logger's file once")
    same(other, "elsewhere", "...and is not repeated in the other one")
  end

  -- A write that fails: the path is a folder for the time being.
  do
    local file = tmp("-failed.jsonl")
    local log = new(file)
    log.info("a")
    log.file = vim.fn.fnamemodify(file, ":h")
    log.info("lost write")
    eq(log.flush(), false, "flush: false when it cannot write")
    log.file = file
    log.info("b")
    log.flush()
    same(file, "a,b,lost write", "a failed write is made up for")
  end

  -- A record from a fast event is in the file already; flush leaves it at that.
  do
    local file = tmp("-fast.jsonl")
    local log = new(file)
    log.info("a")
    local done = false
    local timer = assert(vim.uv.new_timer())
    timer:start(0, 0, function()
      timer:close()
      log.info("fast")
      done = true
    end)
    vim.wait(2000, function()
      return done
    end, 5)
    log.flush()
    log.flush()
    local seen = messages(file)
    table.sort(seen)
    eq(table.concat(seen, ","), "a,fast", "a record from a fast event stands in the file once")
  end

  -- ------------------------------------------------ the file changes under it
  do
    local file = tmp("-rotated.jsonl")
    local log = new(file)
    log.info("a")
    log.info("b")
    local rotated = file .. ".1"
    assert(os.rename(file, rotated))
    log.info("c")
    log.flush()
    same(file, "c,a,b", "rotated: the new file gets the ring")
    same(rotated, "a,b", "rotated: the old file is left alone")

    assert(os.remove(file))
    log.flush()
    same(file, "a,b,c", "deleted: the ring is written again")

    local renamed = tmp("-renamed.jsonl")
    log.file = renamed
    log.flush()
    log.flush()
    same(renamed, "a,b,c", "another file name: the ring once")
  end

  -- A sink that changes the record does not make it look unwritten.
  do
    local file = tmp("-mutated.jsonl")
    local log = new(file)
    log.add_sink(function(record)
      record.msg = "changed"
    end)
    log.info("a")
    log.flush()
    same(file, "a", "a record changed by a sink is not appended again")
  end

  -- ------------------------------------------------------ shared and large
  do
    local file = tmp("-shared.jsonl")
    local one, two = new(file), new(file, { name = "flushtwo" })
    one.info("one")
    two.info("two")
    -- Another process behind them: enough that the lines above lie far before
    -- the end of the file, across several reads, one line longer than a read.
    local f = assert(io.open(file, "ab"))
    f:write(('{"msg":"%s"}\n'):format(("x"):rep(150000)))
    for _ = 1, 3000 do
      f:write('{"msg":"noise","pad":"' .. ("y"):rep(60) .. '"}\n')
    end
    f:close()
    local size = vim.uv.fs_stat(file).size
    one.flush()
    two.flush()
    eq(vim.uv.fs_stat(file).size, size, "lines far up in a shared file are found")
  end

  -- The search goes back a few MiB only, so that exit never reads a huge file through. A line that lies before
  -- that is appended again: twice is better than not at all.
  do
    local file = tmp("-buried.jsonl")
    local log = new(file)
    log.info("a")
    log.info("b")
    local f = assert(io.open(file, "ab"))
    local block = ('{"msg":"noise","pad":"' .. ("y"):rep(1000) .. '"}\n'):rep(1024)
    for _ = 1, 6 do
      f:write(block)
    end
    f:close()
    local size = vim.uv.fs_stat(file).size
    eq(log.flush(), true, "buried: flush succeeds")
    local grown = vim.uv.fs_stat(file).size
    ok(grown > size, "buried: lines out of reach are appended again")
    log.flush()
    eq(vim.uv.fs_stat(file).size, grown, "buried: and found at the end from then on")
  end

  -- A file edited to CRLF still counts as holding its lines.
  do
    local file = tmp("-crlf.jsonl")
    local log = new(file)
    log.info("a")
    log.info("b")
    local f = assert(io.open(file, "rb"))
    local text = f:read("*a"):gsub("\n", "\r\n")
    f:close()
    f = assert(io.open(file, "wb"))
    f:write(text)
    f:close()
    local size = vim.uv.fs_stat(file).size
    log.flush()
    eq(vim.uv.fs_stat(file).size, size, "CRLF line ends: nothing is appended")
  end

  -- Half a line at the end (a write that broke off) glues nothing to it.
  do
    local file = tmp("-torn.jsonl")
    local log = new(file)
    log.info("a")
    log.info("b")
    local lines = H.read_lines(file)
    local half = lines[2]:sub(1, 20)
    local f = assert(io.open(file, "wb"))
    f:write(lines[1] .. "\n" .. half)
    f:close()
    log.flush()
    log.flush()
    same(file, "a,b", "the line cut off is written whole, once", half)
    ok(#H.read_lines(file) == 3, "on a line of its own")
  end
end
