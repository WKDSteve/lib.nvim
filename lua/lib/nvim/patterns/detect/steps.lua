---@module 'lib.nvim.patterns.detect.steps'
--- The scan of `lib.nvim.patterns.detect` in slices (`detect.scan_steps`), so that a view inside the editor
--- does not stop it for the seconds a large tree takes.
---
--- The work of a scan runs in one coroutine. It hands the editor its turn
---   * inside a file: every walk over a tree passes `detectors.tick()`, which yields when the slice has had
---     its time;
---   * while a large file is parsed: Neovim parses in slices of its own (`parser:parse(nil, on_parse)`);
---   * between two files, where the progress is reported.
--- The folder walk in front of it is `collect_recursive.files_async`.
---
--- Callbacks of the caller run outside of the coroutine: a scan started from one of them is a plain call.

local detectors = require("lib.nvim.patterns.detect.detectors")

local M = {}

local DEFAULT_BUDGET_MS = 5
--- How often a parse that ran out of 'redrawtime' is taken up again.
local PARSE_RETRIES = 20

--- The scan running under each key: the next one under the same key discards it.
---@type table<string, Lib.Patterns.Detect.Handle>
local running = {}

---@return number
local function now_ms()
  return vim.uv.hrtime() / 1e6
end

---Whether the running coroutine can give way here; a Lua that cannot tell (PUC 5.1) counts as yes.
---@return boolean
local function may_yield()
  local isyieldable = coroutine.isyieldable
  return isyieldable == nil or isyieldable()
end

---@param what string
---@param err any
local function report(what, err)
  vim.notify(
    ("[lib.nvim.patterns.detect] %s failed: %s"):format(what, tostring(err)),
    vim.log.levels.ERROR
  )
end

--- A source above this size is parsed through a scratch buffer: Neovim slices the parse of a buffer, not
--- that of a string (0.12: the time limit behind `parser:parse(nil, on_parse)` does not apply to it, a
--- source of 750 KB held the editor for 150 ms). Below it a string parse takes a few milliseconds.
local BUFFER_PARSE_BYTES = 32 * 1024

--- Lines copied into the scratch buffer before the next point at which a slice may end.
local CHUNK_LINES = 2000

---What one scan holds outside of Lua's memory.
---@class Lib.Patterns.Detect.ScanState
---@field buf? integer  # the scratch buffer of the file being parsed
---@field lost fun()  # the scratch buffer was removed by someone else

---@param state Lib.Patterns.Detect.ScanState
local function drop_buffer(state)
  local buf = state.buf
  state.buf = nil
  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
end

---A parser over a scratch buffer that holds `src` byte for byte; nil when there is no buffer to be had.
---@param src string
---@param state Lib.Patterns.Detect.ScanState
---@return Lib.Patterns.Detect.Parser?
local function buffer_parser(src, state)
  local lines = vim.split(src, "\n", { plain = true })
  if lines[#lines] == "" then
    lines[#lines] = nil -- the buffer ends every line itself
  end
  local made, buf = pcall(vim.api.nvim_create_buf, false, true)
  if not made or buf == 0 then
    return nil
  end
  state.buf = buf
  -- Removed from outside (`:bwipeout`, `:bunload`), a parse in the background never calls back. `drop_buffer`
  -- forgets the buffer before it deletes it, so the scan's own removal does not count. `on_detach` comes also
  -- under `:noautocmd`, where `BufWipeout` does not; the editor is in the middle of the removal there.
  vim.api.nvim_buf_attach(buf, false, {
    on_detach = function()
      if state.buf == buf then
        state.buf = nil
        vim.schedule(state.lost)
      end
    end,
  })
  vim.bo[buf].undolevels = -1
  for from = 1, #lines, CHUNK_LINES do
    detectors.tick()
    local chunk = vim.list_slice(lines, from, from + CHUNK_LINES - 1)
    vim.api.nvim_buf_set_lines(buf, from - 1, -1, false, chunk)
  end
  local ok, parser = pcall(vim.treesitter.get_parser, buf, "lua")
  return ok and parser or nil
end

---Parse `src` from inside the scan's coroutine; yields "wait" when Neovim goes on parsing in the
---background, and `resume` is called when it has finished. (Neovim 0.10 knows no callback here: it
---parses at once and returns the trees.)
---
---A parse that takes longer than 'redrawtime' is reported as "TIMEOUT", without trees. It is taken up
---again, a bounded number of times, and through a buffer: a parser over a buffer goes on where it was,
---one over a string starts from the beginning every time.
---@param src string
---@param resume fun()
---@param state Lib.Patterns.Detect.ScanState
---@return Lib.Patterns.Detect.Tree?
local function parse(src, resume, state)
  local parser
  if #src > BUFFER_PARSE_BYTES then
    parser = buffer_parser(src, state)
  end
  detectors.tick()
  if not parser then
    local okp, string_parser = pcall(vim.treesitter.get_string_parser, src, "lua")
    if not okp then
      return nil
    end
    parser = string_parser
  end
  for _ = 0, PARSE_RETRIES do
    local done, waiting = false, false
    local trees, failed
    local okt, at_once = pcall(function()
      return parser:parse(nil, function(err, parsed)
        done, failed, trees = true, err, parsed
        if waiting then
          waiting = false
          resume()
        end
      end)
    end)
    if not okt then
      return nil
    end
    if not done then
      if at_once then
        return at_once[1]
      end
      waiting = true
      -- `resume` is deferred: the parser has let go of this parse by the time it is asked again
      coroutine.yield("wait")
    end
    if failed ~= "TIMEOUT" then
      return trees and trees[1]
    end
    if not state.buf then
      parser = buffer_parser(src, state) or parser
    end
  end
  return nil
end

---What the coroutine does: every file, then the order of the result.
---@param files string[]
---@param plan Lib.Patterns.Detect.Plan
---@param opts Lib.Patterns.Detect.StepOpts
---@param scan table  # the helpers of `lib.nvim.patterns.detect`
---@param resume fun()
---@param state Lib.Patterns.Detect.ScanState
---@return Lib.Patterns.Detect.Finding[], Lib.Patterns.Detect.Stats
local function work(files, plan, opts, scan, resume, state)
  ---@type Lib.Patterns.Detect.Stats
  local stats = { files = 0, parsed = 0, skipped = 0 }
  local findings = {}

  local todo = {}
  for _, full in ipairs(files) do
    detectors.tick()
    local rel = scan.lua_rel(plan, full)
    if rel then
      todo[#todo + 1] = { full = full, rel = rel }
    end
  end

  local file_opts = scan.per_file(opts)
  for i, file in ipairs(todo) do
    local found
    if scan.fits(plan, file.full) then
      local f = io.open(file.full, "rb")
      if f then
        local src = f:read("*a") or ""
        f:close()
        local tree = parse(src, resume, state)
        if tree then
          file_opts.path = file.rel
          found = scan.findings_of(src, tree, file_opts)
        end
        drop_buffer(state)
      end
    end
    scan.collect(file.rel, found, findings, stats)
    coroutine.yield("progress", i, #todo, file.rel)
  end

  findings = scan.complete(plan, todo, findings, opts, function(src, fn)
    local tree = parse(src, resume, state)
    if tree then
      fn(tree:root())
    end
    drop_buffer(state)
  end)
  return findings, stats
end

---Start a scan in steps (`detect.scan_steps`, which has checked the arguments).
---@param plan Lib.Patterns.Detect.Plan
---@param opts Lib.Patterns.Detect.StepOpts
---@param on_done fun(findings: Lib.Patterns.Detect.Finding[]|nil, stats: Lib.Patterns.Detect.Stats|string)
---@param scan table  # the helpers of `lib.nvim.patterns.detect`
---@return Lib.Patterns.Detect.Handle
function M.start(plan, opts, on_done, scan)
  local key = opts.key or "default"
  local budget = opts.budget_ms or DEFAULT_BUDGET_MS
  local defer = opts.defer or vim.schedule
  local cancel_walk
  ---@type Lib.Patterns.Detect.ScanState
  local state = { lost = function() end } -- set below, once `finish` exists

  ---@type Lib.Patterns.Detect.Handle
  local handle
  handle = {
    done = false,
    cancelled = false,
    cancel = function()
      if handle.done or handle.cancelled then
        return
      end
      handle.cancelled = true
      if cancel_walk then
        cancel_walk()
      end
      drop_buffer(state)
      if running[key] == handle then
        running[key] = nil
      end
    end,
  }

  if running[key] then
    running[key]:cancel()
  end
  running[key] = handle

  local function finish(findings, stats)
    handle.done = true
    drop_buffer(state)
    if running[key] == handle then
      running[key] = nil
    end
    local ok, err = pcall(on_done, findings, stats)
    if not ok then
      report("on_done", err)
    end
  end

  function state.lost()
    if not (handle.done or handle.cancelled) then
      finish(nil, "scan failed: the scratch buffer was removed while its file was being parsed")
    end
  end

  ---@type thread
  local co
  local files

  local function pump()
    if handle.cancelled or handle.done then
      return
    end
    local deadline = now_ms() + budget
    local function pause()
      -- only the scan's own coroutine gives way: an autocommand that fires for the scratch buffer may run
      -- the detector too, and there is nothing to yield to from there. Neovim 0.13 runs it in this very coroutine,
      -- behind a C call that cannot be left: `isyieldable` (LuaJIT) knows that one.
      if now_ms() >= deadline and coroutine.running() == co and may_yield() then
        coroutine.yield("pause")
      end
    end
    local function resume_later()
      defer(pump)
    end

    repeat
      detectors.set_pause(pause)
      local ok, what, a, b, c = coroutine.resume(co, files, plan, opts, scan, resume_later, state)
      detectors.set_pause(nil)
      if handle.cancelled then
        -- cancelled from inside the slice: nothing is reported, the buffer may have gone under its feet
        drop_buffer(state)
        return
      end
      if not ok then
        return finish(nil, "scan failed: " .. tostring(what))
      end
      if coroutine.status(co) == "dead" then
        return finish(what, a)
      end
      if what == "wait" then
        return
      end
      if what == "progress" and opts.on_progress then
        local okp, err = pcall(opts.on_progress, a, b, c)
        if not okp then
          report("on_progress", err)
        end
        if handle.cancelled then
          return
        end
      end
    until now_ms() >= deadline
    defer(pump)
  end

  cancel_walk = require("lib.nvim.fs.collect_recursive").files_async(
    plan.root,
    plan.walk,
    function(found)
      if handle.cancelled then
        return
      end
      files = found
      co = coroutine.create(work)
      defer(pump)
    end
  )

  return handle
end

return M
