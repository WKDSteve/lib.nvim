-- TESTS/logger_fast_event_spec.lua — a record from a fast event is written at once.

return function(H)
  local eq, ok = H.eq, H.ok
  local L = require("lib.nvim.logger")

  L.set_enabled(true)
  L.set_level(nil)
  L.only_tags(nil)

  -- A folder that does not exist yet: the fast event has to create it.
  local function tmp(name)
    return vim.fs.normalize(H.tmpfile("-fast-dir")) .. "/deeper/" .. name
  end

  local function new(file)
    return L.new({ name = "fastnow", file = file, capture = false, notify_level = "off" })
  end

  -- The messages in `file`, in file order. `io` only: read in a fast event too.
  local function messages(file)
    local out = {}
    local f = io.open(file, "rb")
    if not f then
      return ""
    end
    for line in f:lines() do
      out[#out + 1] = vim.json.decode(line).msg
    end
    f:close()
    return table.concat(out, ",")
  end

  -- Run `fn` in a timer callback and wait for it; an error in it fails the spec.
  local function in_fast_event(fn)
    local done, passed, err = false, false, nil
    local timer = assert(vim.uv.new_timer())
    timer:start(0, 0, function()
      timer:close()
      passed, err = pcall(function()
        assert(vim.in_fast_event(), "not a fast event")
        fn()
      end)
      done = true
    end)
    ok(
      vim.wait(5000, function()
        return done
      end, 5),
      "the timer callback ran"
    )
    ok(passed, "in the fast event: " .. tostring(err))
  end

  -- ------------------------------------------------------- written at once
  do
    local file = tmp("now.jsonl")
    local log = new(file)
    local seen, flushed, after
    in_fast_event(function()
      log.info("b")
      seen = messages(file)
      log.info("c")
      flushed = log.flush()
      after = messages(file)
    end)
    eq(seen, "b", "in the file before the callback returns, in a new folder")
    eq(flushed, true, "flush in a fast event: the file holds everything")
    eq(after, "b,c", "...and it appends nothing")
    log.info("d")
    log.flush()
    eq(messages(file), "b,c,d", "once, also after a later flush")
  end

  -- ------------------------------------------------------- order and storm
  do
    local file = tmp("order.jsonl")
    local log = new(file)
    local want = { "main-1" }
    log.info("main-1")
    in_fast_event(function()
      for i = 1, 150 do
        want[#want + 1] = "fast-" .. i
        log.info("fast-" .. i)
      end
    end)
    log.info("main-2")
    want[#want + 1] = "main-2"
    log.flush()
    eq(messages(file), table.concat(want, ","), "all of them, once, in the order of the calls")
  end

  -- ------------------------------------------------- a write that fails there
  do
    local file = tmp("failed.jsonl")
    local log = new(file)
    log.info("a")
    log.file = vim.fs.dirname(file) -- a folder cannot be appended to
    in_fast_event(function()
      log.info("lost write")
      assert(log.flush() == false, "flush says so")
    end)
    log.file = file
    log.flush()
    eq(messages(file), "a,lost write", "flush makes up for it")
  end
end
