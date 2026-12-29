-- TESTS/patterns_detect_steps_spec.lua -- lib.nvim.patterns.detect, the scan in steps
--
-- `scan_steps` must answer what `scan` answers, without holding the editor: the bound on a slice is checked
-- in processor time (a loaded machine does not count against it) and generously, because Windows counts that
-- time in steps of 15.6 ms. A slice that ran through a whole large file takes several hundred.
return function(H)
  local eq, ok = H.eq, H.ok
  local detect = require("lib.nvim.patterns.detect")

  local function write(path, src)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local f = assert(io.open(path, "wb"))
    f:write(src)
    f:close()
  end

  local REGISTRY = [[
local providers = {}
local M = {}
function M.register(name, fn) providers[name] = fn end
function M.get(name) return providers[name] end
return M
]]

  local MEMO = [[
local cache = {}
local function size_of(path)
  local hit = cache[path]
  if hit then return hit end
  local v = compute(path)
  cache[path] = v
  return v
end
return size_of
]]

  ---@return string
  local function tree()
    local root = vim.fn.tempname():gsub("\\", "/")
    write(root .. "/lua/b.lua", REGISTRY)
    write(root .. "/lua/sub/a.lua", MEMO .. "\n" .. REGISTRY:gsub("providers", "readers"))
    write(root .. "/lua/uses.lua", 'local r = require("lib.nvim.registry")\n')
    write(root .. "/lua/big.lua", MEMO .. ("-- filler\n"):rep(300))
    write(root .. "/lua/notes.txt", REGISTRY)
    write(root .. "/TESTS/t.lua", REGISTRY)
    return root
  end

  ---Start a scan and collect what it reports.
  ---@param root string
  ---@param opts? table
  local function start(root, opts)
    local run = { calls = 0, progress = {} }
    opts = opts or {}
    local on_progress = opts.on_progress
    opts.on_progress = function(done, total, path)
      run.progress[#run.progress + 1] = { done = done, total = total, path = path }
      if on_progress then
        on_progress(run)
      end
    end
    run.handle = assert(detect.scan_steps(root, opts, function(findings, stats)
      run.calls = run.calls + 1
      run.findings, run.stats = findings, stats
    end))
    return run
  end

  local function wait(run)
    ok(
      vim.wait(30000, function()
        return run.calls > 0
      end, 5),
      "the scan in steps did not finish"
    )
    return run
  end

  local function same_as_scan()
    local root = tree()
    local ref, ref_stats = detect.scan(root, { max_bytes = 2000 })
    local run = start(root, { max_bytes = 2000 })
    eq(run.calls, 0, "scan_steps returns before the scan is done")
    wait(run)
    eq(run.calls, 1, "on_done once")
    ok(run.handle.done and not run.handle.cancelled)
    ok(#ref >= 4, "the tree has findings")
    ok(vim.deep_equal(run.findings, ref), "findings: " .. vim.inspect(run.findings))
    ok(vim.deep_equal(run.stats, ref_stats), "stats: " .. vim.inspect(run.stats))
    eq(ref_stats.skipped, 1, "the file over max_bytes")

    eq(#run.progress, ref_stats.files, "progress once per Lua file")
    for i, p in ipairs(run.progress) do
      eq(p.done, i)
      eq(p.total, ref_stats.files)
      ok(p.path:match("^lua/.+%.lua$") ~= nil, "a path relative to the root: " .. p.path)
    end

    -- options that filter work the same way
    local opts = { patterns = { "memoize" }, min_confidence = 0.8, exclude = { "sub" } }
    local filtered = detect.scan(root, opts)
    local again = wait(start(root, vim.deepcopy(opts)))
    ok(vim.deep_equal(again.findings, filtered), "patterns, min_confidence and exclude")
    vim.fn.delete(root, "rf")
  end

  local function cancel()
    local root = tree()
    local finished = wait(start(root))

    local at_once = start(root)
    at_once.handle:cancel()
    ok(at_once.handle.cancelled)

    local midway = start(root, {
      on_progress = function(run)
        run.handle:cancel()
      end,
    })
    vim.wait(500, function()
      return at_once.calls > 0 or midway.calls > 0
    end, 5)
    eq(at_once.calls, 0, "cancelled before the first slice")
    eq(midway.calls, 0, "cancelled from on_progress")
    eq(#midway.progress, 1, "nothing runs after cancel")

    finished.handle:cancel()
    ok(not finished.handle.cancelled, "cancelling a finished scan changes nothing")
    vim.fn.delete(root, "rf")
  end

  local function newest_wins()
    local root = tree()
    local first = start(root)
    local second = start(root)
    ok(first.handle.cancelled, "a second start discards the first")
    wait(second)
    eq(first.calls, 0)

    local other = start(root, { key = "other" })
    local mine = start(root, { key = "mine" })
    wait(other)
    wait(mine)

    -- a start that is refused discards nothing
    local running = start(root)
    local handle, reason = detect.scan_steps("this/dir/does/not/exist", nil, function() end)
    eq(handle, nil)
    ok(tostring(reason):find("not a directory", 1, true) ~= nil)
    wait(running)

    -- a scan started from on_done is not discarded by the one that is ending
    local chained
    local outer = assert(detect.scan_steps(root, nil, function()
      chained = start(root)
    end))
    vim.wait(30000, function()
      return chained ~= nil and chained.calls > 0
    end, 5)
    ok(outer.done and chained and chained.calls == 1, "a scan from on_done runs to its end")
    vim.fn.delete(root, "rf")
  end

  local function failure()
    local root = tree()
    local detectors = require("lib.nvim.patterns.detect.detectors")
    local run
    H.with_patched(detectors, "registry", function()
      error("boom")
    end, function()
      run = wait(start(root))
    end)
    eq(run.findings, nil)
    ok(tostring(run.stats):find("boom", 1, true) ~= nil, "the reason: " .. tostring(run.stats))
    vim.fn.delete(root, "rf")
  end

  ---A tree with one Lua file of 750 KB: seconds of work for one call, hundreds of slices in steps.
  ---@return string
  local function huge_tree()
    local root = vim.fn.tempname():gsub("\\", "/")
    local parts = {}
    for i = 1, 4500 do
      local part = MEMO:gsub("return size_of\n", "")
      part = part:gsub("cache", "cache" .. (i % 150))
      parts[#parts + 1] = (part:gsub("size_of", "size_of" .. i))
    end
    write(root .. "/lua/huge.lua", table.concat(parts))
    return root
  end

  local function slices()
    local root = huge_tree()
    local buffers = #vim.api.nvim_list_bufs()

    local function cpu_ms()
      local r = vim.uv.getrusage()
      return (r.utime.sec + r.stime.sec) * 1000 + (r.utime.usec + r.stime.usec) / 1000
    end

    local count, worst = 0, 0
    local run = wait(start(root, {
      defer = function(fn)
        vim.schedule(function()
          local before = cpu_ms()
          fn()
          count = count + 1
          worst = math.max(worst, cpu_ms() - before)
        end)
      end,
    }))
    ok(worst <= 150, ("a slice took %.0f ms of processor time"):format(worst))
    ok(count >= 25, ("only %d slices for one large file"):format(count))
    ok(run.findings ~= nil and #run.findings > 0, "the large file has findings")
    eq(#vim.api.nvim_list_bufs(), buffers, "the buffer of the large file is gone")
    local ref = detect.scan(root)
    ok(vim.deep_equal(run.findings, ref), "a file parsed through a buffer gives what scan gives")
    vim.fn.delete(root, "rf")
  end

  -- An autocommand that fires for the scratch buffer runs inside a slice, outside of the scan's coroutine:
  -- what it does with the detector is a plain call, and a cancel from there ends the scan quietly.
  local function from_an_autocmd()
    local root = vim.fn.tempname():gsub("\\", "/")
    write(root .. "/lua/big.lua", MEMO .. ("-- filler\n"):rep(5000))

    local seen
    local au = vim.api.nvim_create_autocmd("BufNew", {
      callback = function()
        seen = { pcall(detect.scan_source, REGISTRY) }
      end,
    })
    -- a budget of nothing: every point at which a slice may end is one
    local run = wait(start(root, { budget_ms = 0 }))
    vim.api.nvim_del_autocmd(au)
    ok(seen ~= nil, "the autocommand ran")
    ok(seen[1] and seen[2] ~= nil and #seen[2] == 1, "a plain scan inside: " .. vim.inspect(seen))
    ok(vim.deep_equal(run.findings, detect.scan(root)), "and the scan in steps goes on")

    local cancelled
    au = vim.api.nvim_create_autocmd("BufNew", {
      callback = function()
        cancelled.handle:cancel()
      end,
    })
    cancelled = start(root)
    vim.wait(1000, function()
      return cancelled.calls > 0
    end, 5)
    vim.api.nvim_del_autocmd(au)
    ok(cancelled.handle.cancelled)
    eq(cancelled.calls, 0, "cancelled from inside a slice: on_done is not called")
    vim.fn.delete(root, "rf")
  end

  -- cancelled while the large file is being parsed: the scratch buffer goes with the scan
  local function cancel_in_parse()
    local root = huge_tree()
    local buffers = #vim.api.nvim_list_bufs()
    local queue = {}
    local run = start(root, {
      defer = function(fn)
        queue[#queue + 1] = fn
      end,
    })
    local seen = false
    for _ = 1, 100 do
      vim.wait(2000, function()
        return #queue > 0
      end, 5)
      local slice = table.remove(queue, 1)
      if not slice then
        break
      end
      slice()
      if #vim.api.nvim_list_bufs() > buffers then
        seen = true
        break
      end
    end
    ok(seen, "a large file is parsed through a scratch buffer")
    run.handle:cancel()
    eq(#vim.api.nvim_list_bufs(), buffers, "cancel removes the scratch buffer")
    vim.wait(300, function()
      return #queue > 0
    end, 5)
    for _, slice in ipairs(queue) do
      slice()
    end
    eq(run.calls, 0, "nothing comes after cancel")
    vim.fn.delete(root, "rf")
  end

  -- The scratch buffer is removed from outside while Neovim parses it in the background: the parse never
  -- calls back, so the scan has to end by itself.
  local function wiped_in_parse()
    local root = huge_tree()
    local removals = {
      wipe = function(buf)
        vim.api.nvim_buf_delete(buf, { force = true })
      end,
      noautocmd = function(buf)
        vim.cmd("noautocmd bwipeout! " .. buf)
      end,
      unload = function(buf)
        vim.cmd("bunload! " .. buf)
      end,
    }
    for name, remove in pairs(removals) do
      local before = {}
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        before[buf] = true
      end
      local queue = {}
      local run = start(root, {
        defer = function(fn)
          queue[#queue + 1] = fn
        end,
      })
      -- run slices until one leaves nothing queued: it is waiting for the parse
      local scratch
      for _ = 1, 1000 do
        vim.wait(2000, function()
          return #queue > 0
        end, 5)
        local slice = table.remove(queue, 1)
        if not slice then
          break
        end
        slice()
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
          if not before[buf] then
            scratch = buf
          end
        end
        if scratch and #queue == 0 then
          break
        end
      end
      ok(scratch ~= nil and #queue == 0, name .. ": the scan waits for the parse of its buffer")
      remove(scratch)
      ok(
        vim.wait(3000, function()
          return run.calls > 0
        end, 5),
        name .. ": on_done is not called after the buffer is gone"
      )
      eq(run.findings, nil, name)
      ok(
        tostring(run.stats):find("scratch buffer", 1, true) ~= nil,
        name .. ": " .. tostring(run.stats)
      )
      ok(run.handle.done, name)
      ok(not vim.api.nvim_buf_is_loaded(scratch), name .. ": no loaded scratch buffer is left")
      vim.wait(100)
      for _, slice in ipairs(queue) do
        slice()
      end
      eq(run.calls, 1, name .. ": on_done once")
    end
    vim.fn.delete(root, "rf")
  end

  -- A parse that runs out of 'redrawtime' answers "TIMEOUT" and no trees: it is taken up again, not read
  -- as a file without findings.
  local function parse_timeout()
    local root = vim.fn.tempname():gsub("\\", "/")
    -- under the size that is parsed through a buffer at once, and far more than 1 ms of work
    write(
      root .. "/lua/memo.lua",
      MEMO .. ("local x = { a = 1, b = function() return 2 end }\n"):rep(400)
    )
    local ref = detect.scan(root)
    ok(#ref > 0, "the file has findings")
    local buffers = #vim.api.nvim_list_bufs()

    local redrawtime = vim.o.redrawtime
    vim.o.redrawtime = 1
    local okr, run = pcall(function()
      return wait(start(root))
    end)
    vim.o.redrawtime = redrawtime
    assert(okr, run)
    ok(vim.deep_equal(run.findings, ref), "after a timeout the findings are there")
    eq(run.stats.skipped, 0, "and the file is not skipped")
    eq(#vim.api.nvim_list_bufs(), buffers, "no buffer is left")

    -- a parse that never gets through ends the file, not the scan
    local calls = 0
    local never = {
      parse = function(_, _, on_parse)
        calls = calls + 1
        vim.schedule(function()
          on_parse("TIMEOUT")
        end)
      end,
    }
    local real_string, real_buffer = vim.treesitter.get_string_parser, vim.treesitter.get_parser
    vim.treesitter.get_string_parser = function()
      return never
    end
    vim.treesitter.get_parser = function()
      return never
    end
    okr, run = pcall(function()
      return wait(start(root))
    end)
    vim.treesitter.get_string_parser, vim.treesitter.get_parser = real_string, real_buffer
    assert(okr, run)
    eq(#run.findings, 0, "a parse that never gets through gives nothing")
    eq(run.stats.skipped, 1, "and the file counts as skipped")
    ok(calls >= 21 and calls <= 2 * 21, ("asked %d times: not without end"):format(calls))
    eq(#vim.api.nvim_list_bufs(), buffers, "no buffer is left")
    vim.fn.delete(root, "rf")
  end

  local blocks = {
    parse_timeout,
    same_as_scan,
    cancel,
    newest_wins,
    failure,
    slices,
    cancel_in_parse,
    from_an_autocmd,
    wiped_in_parse,
  }
  local failed = {}
  for i, block in ipairs(blocks) do
    local okb, err = pcall(block)
    if not okb then
      failed[#failed + 1] = ("block %d: %s"):format(i, tostring(err))
    end
  end
  ok(#failed == 0, table.concat(failed, "\n"))
end
