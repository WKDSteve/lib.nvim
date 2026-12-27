---@module 'lib.nvim.fs.jsonl'
--- Read a JSONL file (one JSON value per line) bounded and tolerant: a line that does not decode is counted, not
--- thrown, and the limits keep a log that grew too large from filling the memory.
---
--- Appending is `lib.nvim.fs.write.append`; this is the reading half. `read` returns every record at once, `iter`
--- one at a time (the file is read in blocks, never whole).
---
---```lua
--- local jsonl = require("lib.nvim.fs.jsonl")
--- local records, info = jsonl.read(path, { max_bytes = 8 * 1024 * 1024, luanil = true })
--- -- info.skipped: lines that were not valid JSON; info.truncated: a limit stopped the read
---```

local uv = vim.uv or vim.loop
local strip_bom = require("lib.lua.strings.core").strip_bom

local M = {}

local BLOCK = 64 * 1024

---@param opts Lib.Fs.Jsonl.Opts|nil
---@return table
local function decode_opts(opts)
  if opts and opts.luanil then
    return { luanil = { object = true, array = true } }
  end
  return {}
end

---Open `path` and return a function that gives the next line (without its line ending), nil at the end.
---@param path string
---@param opts Lib.Fs.Jsonl.Opts
---@param info Lib.Fs.Jsonl.Info
---@return fun(): string|nil next_line
---@return fun() close
local function open_lines(path, opts, info)
  local function none() end
  if type(path) ~= "string" then
    info.err = "invalid arguments"
    return none, none
  end
  local stat = uv.fs_stat(path)
  if not stat then
    info.err = "not found: " .. path
    return none, none
  end
  if stat.type ~= "file" then
    info.err = "not a regular file: " .. path
    return none, none
  end
  local fd, open_err = uv.fs_open(path, "r", 438)
  if not fd then
    info.err = "open failed: " .. tostring(open_err or path)
    return none, none
  end

  local max_bytes, max_line = opts.max_bytes, opts.max_line_bytes
  -- `buf` from `pos` on is what was read and not handed out. A line that goes on past a block waits in `held`:
  -- cutting `buf` after each line, or adding each block to it, would copy all of it every time.
  local buf, pos = "", 1
  local held, held_len = {}, 0
  local at_eof, discarding, closed = false, false, false

  local function close()
    if not closed then
      closed = true
      uv.fs_close(fd)
    end
  end

  -- Read the next block into `buf`, which is used up; a `max_bytes` limit ends the file there.
  local function fill()
    buf, pos = "", 1
    local want = BLOCK
    if max_bytes then
      want = math.min(want, max_bytes + 1 - info.bytes)
    end
    local chunk, read_err = "", nil
    if want > 0 then
      chunk, read_err = uv.fs_read(fd, want, info.bytes)
    end
    if not chunk then
      -- not the end of the file: what is held of the current line is a part of it, and no record
      info.err = "read failed: " .. tostring(read_err)
      info.truncated = true
    end
    if not chunk or chunk == "" then
      at_eof = true
      return
    end
    if max_bytes and info.bytes + #chunk > max_bytes then
      chunk = chunk:sub(1, max_bytes - info.bytes)
      info.truncated = true
      at_eof = true
    end
    info.bytes = info.bytes + #chunk
    buf = chunk
  end

  ---`rest` with what is held in front of it.
  ---@param rest string
  ---@return string
  local function whole(rest)
    if #held > 0 then
      held[#held + 1] = rest
      rest = table.concat(held)
      held, held_len = {}, 0
    end
    return rest
  end

  local function next_line()
    while true do
      local nl = buf:find("\n", pos, true)
      if nl then
        local line = whole(buf:sub(pos, nl - 1))
        pos = nl + 1
        if discarding then
          discarding = false -- the tail of a line that was already counted
        elseif max_line and #line > max_line then
          info.skipped = info.skipped + 1
        else
          return (line:gsub("\r$", ""))
        end
      elseif at_eof then
        local line = whole(buf:sub(pos))
        buf, pos = "", 1
        close()
        if discarding or info.truncated then
          return nil -- a dropped line was already counted (or cut by the byte limit)
        end
        if line == "" then
          return nil
        end
        if max_line and #line > max_line then
          info.skipped = info.skipped + 1
          return nil
        end
        return (line:gsub("\r$", ""))
      else
        if not discarding and pos <= #buf then
          held[#held + 1] = buf:sub(pos)
          held_len = held_len + #held[#held]
          if max_line and held_len > max_line then
            -- a line without an end that is already too long: drop what is held, count it once
            discarding = true
            info.skipped = info.skipped + 1
            held, held_len = {}, 0
          end
        end
        fill()
      end
    end
  end

  return next_line, close
end

---Iterate the records of a JSONL file one at a time. Call the returned function until it gives `nil` (the file is
---then closed), or `info.close()` to stop early. `info` is filled while iterating.
---@param path string
---@param opts? Lib.Fs.Jsonl.Opts
---@return fun(): any|nil next_record
---@return Lib.Fs.Jsonl.Info info
function M.iter(path, opts)
  opts = opts or {}
  ---@type Lib.Fs.Jsonl.Info
  local info = { skipped = 0, truncated = false, bytes = 0 }
  local next_line, close = open_lines(path, opts, info)
  info.close = close
  local dopts = decode_opts(opts)
  local first = true

  return function()
    while true do
      local line = next_line()
      if line == nil then
        close()
        return nil
      end
      if first then
        first = false
        line = strip_bom(line)
      end
      if line:find("%S") then
        local ok, value = pcall(vim.json.decode, line, dopts)
        if ok and value ~= nil then
          return value
        end
        info.skipped = info.skipped + 1
      end
    end
  end,
    info
end

---Read the records of a JSONL file. A missing or unreadable file gives an empty list and `info.err`.
---@param path string
---@param opts? Lib.Fs.Jsonl.Opts
---@return any[] records
---@return Lib.Fs.Jsonl.Info info
function M.read(path, opts)
  opts = opts or {}
  local next_record, info = M.iter(path, opts)
  local records = {}
  local max_lines = opts.max_lines
  while true do
    if max_lines and #records >= max_lines then
      -- anything left that decodes means the limit cut the read short
      if next_record() ~= nil then
        info.truncated = true
      end
      info.close()
      break
    end
    local record = next_record()
    if record == nil then
      break
    end
    records[#records + 1] = record
  end
  return records, info
end

return M
