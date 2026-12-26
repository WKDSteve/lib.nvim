---@module 'lib.nvim.logger.sinks'
--- Output backends for a logger. Each sink receives already-built, already-
--- sanitized records; level/enabled/tag gating happens in the factory before a
--- record ever reaches here.
---
---   - notify : surface the message through lib.nvim.notify (fast-event safe)
---   - file   : append JSONL lines via lib.nvim.fs.write.append

local M = {}

-- ---------------------------------------------------------------------------
-- notify sink
-- ---------------------------------------------------------------------------

-- Use the scheduled/safe notifier so logging from CursorMoved / LSP callbacks /
-- other fast contexts can never break vim.notify.
local safe = require("lib.nvim.notify.safe")

local LEVEL_METHOD = {
  [vim.log.levels.TRACE] = "debug",
  [vim.log.levels.DEBUG] = "debug",
  [vim.log.levels.INFO] = "info",
  [vim.log.levels.WARN] = "warn",
  [vim.log.levels.ERROR] = "error",
}

---Build a notify sink bound to a prefix.
---@param name string
---@return fun(record: Lib.Logger.Record)
function M.notifier(name)
  local prefix = ("[%s]"):format(name)
  local notifier = safe.create_safe(prefix)
  return function(record)
    local method = LEVEL_METHOD[record.level] or "info"
    notifier[method](record.msg)
  end
end

-- ---------------------------------------------------------------------------
-- file sink
-- ---------------------------------------------------------------------------

local append = require("lib.nvim.fs.write.append")

---Resolve the default log-file path for a logger name (cross-platform).
---@param name string
---@return string
function M.default_path(name)
  local dir = vim.fn.stdpath("log")
  local sep = package.config:sub(1, 1) -- "\\" on Windows, "/" elsewhere
  return table.concat({ dir, "lib-logger", name .. ".jsonl" }, sep)
end

---Append one already encoded record to `path` as a JSONL line. Synchronous and
---defensive.
---@param path string
---@param line string  # `serialize.encode(record)`
---@return boolean ok
---@return string|nil err
function M.write_line(path, line)
  return append(path, line)
end

-- How much of the file is read at a time, from its end towards its start.
local CHUNK = 65536

-- How far back from the end of the file `flush` looks, on top of twice the size
-- of its own lines. It runs on exit too and reads synchronously: a log of
-- hundreds of MB would hold the editor for seconds.
local REACH = 4 * 1024 * 1024

---@internal
---Take out of `wanted` (line -> how often it is still looked for) what the
---file holds. Reads from the end, where the records of a running session are,
---and stops when nothing is left to find or `reach` bytes are read. What lies
---before that, like a file that cannot be read, leaves `wanted` as it is: such
---a line is then appended a second time, never dropped.
---@param f file*
---@param size integer
---@param wanted table<string, integer>
---@param missing integer  # the sum of the counts in `wanted`
---@param reach integer
local function find_lines(f, size, wanted, missing, reach)
  local pos, rest = size, ""
  local floor = math.max(0, size - reach)
  while pos > floor and missing > 0 do
    local n = math.min(CHUNK, pos)
    pos = pos - n
    local chunk = f:seek("set", pos) and f:read(n)
    if not chunk then
      return
    end
    local data = chunk .. rest
    -- Above `pos` the first piece is only the end of a line: keep it for the
    -- next round.
    local cut = pos > 0 and data:find("\n", 1, true) or nil
    if pos > 0 and not cut then
      rest = data
    else
      rest = cut and data:sub(1, cut - 1) or ""
      for line in data:sub((cut or 0) + 1):gmatch("[^\n]+") do
        line = line:gsub("\r$", "")
        local count = wanted[line]
        if count and count > 0 then
          wanted[line] = count - 1
          missing = missing - 1
        end
      end
    end
  end
end

---Append those of `lines` that `path` does not hold yet, in one open/close and
---in the order given (used by flush / crash dump). The file itself is asked,
---not a memory of what was written: it may have been rotated, deleted or never
---written to. A line given twice is in the file twice afterwards. Only the end of
---the file is searched (`REACH`); a line further back is appended again.
---@param path string
---@param lines string[]  # encoded records, without newlines
---@return boolean ok
---@return string|nil err
function M.write_missing(path, lines)
  if #lines == 0 then
    return true, nil
  end
  local wanted, own = {}, 0
  for i = 1, #lines do
    wanted[lines[i]] = (wanted[lines[i]] or 0) + 1
    own = own + #lines[i] + 1
  end

  -- Only a regular file is read: opening a pipe for reading would wait.
  local torn = false
  local stat = (vim.uv or vim.loop).fs_stat(path)
  if stat and stat.type == "file" and stat.size > 0 then
    local f = io.open(path, "rb")
    if f then
      torn = f:seek("set", stat.size - 1) ~= nil and f:read(1) ~= "\n"
      find_lines(f, stat.size, wanted, #lines, REACH + 2 * own)
      f:close()
    end
  end

  -- What is left in `wanted` is missing; the newest of equal lines are taken.
  local out = {}
  for i = #lines, 1, -1 do
    local count = wanted[lines[i]]
    if count > 0 then
      wanted[lines[i]] = count - 1
      table.insert(out, 1, lines[i])
    end
  end
  if #out == 0 then
    return true, nil
  end
  -- A write that broke off left half a line: the first of ours must not be
  -- glued to it.
  return append(path, (torn and "\n" or "") .. table.concat(out, "\n"))
end

return M
