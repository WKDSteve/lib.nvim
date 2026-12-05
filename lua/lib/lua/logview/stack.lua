---@module 'lib.lua.logview.stack'
--- .NET (and Java) stack traces as a tree: the exception head, its inner
--- exceptions (`---> Type: message`), and the `at` frames, with the program's own
--- frames (`Tricentis.*` by default) kept visible and runs of foreign frames
--- folded into one row.
---
---   System.ServiceModel.CommunicationException: No connection could be made …
---     ---> System.Net.Http.HttpRequestException: …
---       ---> System.Net.Sockets.SocketException (10061): …
---         … 4 foreign frames (System.Net.Sockets)
---       … 11 foreign frames (System.Net.Http, System.ServiceModel)
---     at Tricentis.Monitor.Controllers.EventsController.GetTestEvents(String logs)
---     … 23 foreign frames (Microsoft.AspNetCore)
---
--- .NET prints the inner exceptions' heads first and their frames afterwards,
--- innermost first, each block closed by `--- End of inner exception stack
--- trace ---`. So the frames before the first such marker belong to the
--- innermost exception, the next block to the one outside it, and so on.
---
--- Pure Lua, one pass over the lines, no pattern that backtracks over a whole
--- line (SEC-32): exception types are found by walking the line's words.

local M = {}

--- Method-name prefixes of the program's own frames.
M.OWN = { "Tricentis." }

--- Longest line looked at for an exception type: a head is a type plus its
--- message, and the type stands near the start; a 100 kB JSON line written as
--- an exception message is not walked word by word to its end (SEC-32).
M.MAX_SCAN = 2000

---@class Lib.Logview.StackNode
---@field kind "exception"|"frame"|"foreign"|"text"|"marker"
---@field label string
---@field line integer  index into the parsed lines (1-based), for the jump to the original
---@field own? boolean  a frame of the program itself
---@field type? string  exception: the type (`System.Net.Sockets.SocketException`)
---@field children? Lib.Logview.StackNode[]

---@class Lib.Logview.StackCount
---@field frames integer
---@field own integer
---@field inner integer  `--->` lines

--- The frame text of a line (`at X.Y(…)` without the indentation), or nil. A frame
--- names a method with its parameter list, .NET and Java alike; a message line
--- that merely starts with "at" (`at least one retry left`) has no `(` and is none.
---@param line string
---@return string|nil
local function frame_of(line)
  local s = line:find("%S")
  if not s then
    return nil
  end
  if line:sub(s, s + 2) == "at " and line:find("(", s + 3, true) then
    return line:sub(s)
  end
  return nil
end

--- The text after `--->` of an inner exception line, or nil.
---@param line string
---@return string|nil
local function inner_of(line)
  local s = line:find("%S")
  if s and line:sub(s, s + 3) == "--->" then
    return (line:sub(s + 4):gsub("^%s+", ""))
  end
  return nil
end

--- `--- End of inner exception stack trace ---` and `--- End of stack trace from
--- previous location ---` (the latter an async rethrow inside one exception).
---@param line string
---@return "inner"|"previous"|nil
local function end_marker(line)
  local s = line:find("%S")
  if not (s and line:sub(s, s + 3) == "--- ") then
    return nil
  end
  if line:find("End of inner exception stack trace", s, true) then
    return "inner"
  end
  if line:find("End of stack trace from previous location", s, true) then
    return "previous"
  end
  return nil
end

--- Whether a frame belongs to the program itself.
---@param frame string  `at Namespace.Type.Method(…)`
---@param own string[]
---@return boolean
local function is_own(frame, own)
  local name = frame:sub(4)
  for _, prefix in ipairs(own) do
    if name:sub(1, #prefix) == prefix then
      return true
    end
  end
  return false
end

--- The namespace of a frame (`System.Net.Http` of `at System.Net.Http.X.Y(…)`):
--- the first three dotted parts at most, for the summary of a folded run.
---@param frame string
---@return string
local function namespace_of(frame)
  local name = frame:sub(4)
  local parts = {}
  for part in name:gmatch("[^%.%(%s]+") do
    parts[#parts + 1] = part
    if #parts == 3 then
      break
    end
  end
  if #parts > 2 then
    parts[#parts] = nil
  end
  return table.concat(parts, ".")
end

--- The position of an exception type in a line (a dotted word ending in
--- `Exception`, optionally generic or nested: `Foo.BarException`, `Foo+Inner.XException`),
--- or nil. Walks the words: linear, unlike a pattern with a greedy class before `Exception`.
---@param line string
---@return integer|nil start
---@return string|nil type
function M.find_type(line)
  local scan = #line > M.MAX_SCAN and line:sub(1, M.MAX_SCAN) or line
  for start, word in scan:gmatch("()([%w_%.%+`]+)") do
    if #word > 9 and word:sub(-9) == "Exception" and word:find(".", 1, true) then
      local pos = start --[[@as integer]]
      return pos, word
    end
  end
  return nil
end

--- Longest frame looked at for its source location (SEC-32: a frame is one
--- method and its file; a longer line is not walked).
M.MAX_FRAME = 1000

--- Where a frame's source is, as `path:line`, or nil when the frame names no
--- file. .NET writes `at N.T.M(…) in C:\src\T.cs:line 42`; Java writes
--- `at com.example.T.m(T.java:42)` with only the file name, so its package
--- becomes the folders (`com/example/T.java:42`); a nested class `T$Inner` is
--- in the file of `T`. Any other line is given back when it already holds a
--- `path:line` (a Lua traceback `lua/x.lua:12: in function`). Pure.
---@param line string
---@return string|nil
function M.location(line)
  if type(line) ~= "string" or #line > M.MAX_FRAME then
    return nil
  end
  local frame = frame_of(line)
  if frame then
    -- .NET: `) in ` closes the parameter list (a parameter may be called `in`,
    -- a folder of the path may hold " in "), then `<path>:line <n>`
    local at, from = nil, 1
    while true do
      local i = frame:find(") in ", from, true)
      if not i then
        break
      end
      at, from = i, i + 1
    end
    if at then
      local path, n = frame:sub(at + 5):match("^(.-):line (%d+)%s*$")
      if path and path ~= "" then
        return ("%s:%s"):format(path, n)
      end
    end
    -- Java: `(File.java:42)` closes the frame
    local open = frame:find("(", 1, true)
    local file, n = frame:match("%(([%w_%$%.%-]+):(%d+)%)%s*$")
    if open and file then
      local parts = {}
      for part in frame:sub(4, open - 1):gmatch("[^%.]+") do
        parts[#parts + 1] = part
      end
      -- the last part is the method, the one before it the class
      for _ = 1, 2 do
        parts[#parts] = nil
      end
      parts[#parts + 1] = file
      return ("%s:%s"):format(table.concat(parts, "/"), n)
    end
    return nil
  end
  if line:find("[%w_%.%-]+[/\\][^%s:]*:%d+") then
    return (line:gsub("^%s+", ""))
  end
  return nil
end

--- Count frames, own frames and inner exceptions without building the tree (the
--- label of a folded body).
---@param lines string[]
---@param own? string[]
---@return Lib.Logview.StackCount
function M.count(lines, own)
  own = own or M.OWN
  local c = { frames = 0, own = 0, inner = 0 }
  for _, l in ipairs(lines) do
    local f = frame_of(l)
    if f then
      c.frames = c.frames + 1
      if is_own(f, own) then
        c.own = c.own + 1
      end
    elseif inner_of(l) then
      c.inner = c.inner + 1
    end
  end
  return c
end

--- Whether lines hold a stack trace (a frame or an inner exception).
---@param lines string[]
---@return boolean
function M.has_stack(lines)
  for _, l in ipairs(lines) do
    if frame_of(l) or inner_of(l) then
      return true
    end
  end
  return false
end

--- Fold runs of foreign frames: an own frame stays a row, a run of foreign frames
--- becomes one `foreign` node (a single foreign frame stays a row too).
---@param frames Lib.Logview.StackNode[]
---@return Lib.Logview.StackNode[]
local function fold_frames(frames)
  local out, run = {}, {}
  local function flush()
    if #run == 1 then
      out[#out + 1] = run[1]
    elseif #run > 1 then
      local seen, names = {}, {}
      for _, f in ipairs(run) do
        local ns = namespace_of(f.label)
        if not seen[ns] then
          seen[ns] = true
          names[#names + 1] = ns
        end
      end
      if #names > 3 then
        names = { names[1], names[2], names[3], "…" }
      end
      out[#out + 1] = {
        kind = "foreign",
        label = ("… %d foreign frames (%s)"):format(#run, table.concat(names, ", ")),
        line = run[1].line,
        children = run,
      }
    end
    run = {}
  end
  for _, f in ipairs(frames) do
    if f.kind == "frame" and not f.own then
      run[#run + 1] = f
    else
      flush()
      out[#out + 1] = f
    end
  end
  flush()
  return out
end

--- Parse lines into the stack tree.
---
--- `lines[1]` may be the entry's own message (`Unhandled exception! System.X: …`):
--- the first line holding an exception type becomes the outermost exception; lines
--- before it, and lines that are neither frame nor marker, stay as text rows of the
--- exception they follow. A head-like line after frames starts a new top-level
--- exception (`(Inner Exception #1) …` of an AggregateException, a second error).
---@param lines string[]
---@param own? string[]  method prefixes of own frames (default `M.OWN`)
---@return Lib.Logview.StackNode[] roots
function M.parse(lines, own)
  own = own or M.OWN
  local roots = {} ---@type Lib.Logview.StackNode[]
  local chain = {} ---@type Lib.Logview.StackNode[]  outer .. inner of the current exception
  local items = {} ---@type table<Lib.Logview.StackNode, Lib.Logview.StackNode[]>  unfolded rows
  local cur ---@type Lib.Logview.StackNode|nil  where frames go
  local framed = false -- frames were seen since the last head

  local function add(target, node)
    if target then
      items[target][#items[target] + 1] = node
    else
      roots[#roots + 1] = node
    end
  end

  local function exception(label, i, type_)
    local node = { kind = "exception", label = label, line = i, type = type_, children = {} }
    items[node] = {}
    return node
  end

  for i, l in ipairs(lines) do
    local frame = frame_of(l)
    local inner = not frame and inner_of(l)
    local marker = not frame and not inner and end_marker(l)
    if frame then
      add(cur, { kind = "frame", label = frame, line = i, own = is_own(frame, own) })
      framed = true
    elseif inner then
      local _, type_ = M.find_type(inner)
      local node = exception("---> " .. inner, i, type_)
      add(chain[#chain], node)
      chain[#chain + 1] = node
      cur = node
      framed = false
    elseif marker == "inner" then
      -- The innermost exception's frames are done: the next ones are its parent's.
      if #chain > 1 then
        chain[#chain] = nil
      end
      cur = chain[#chain]
    elseif marker == "previous" then
      add(cur, { kind = "marker", label = "— rethrown (async) —", line = i })
    elseif l:find("%S") then
      local start, type_ = M.find_type(l)
      if start and (#chain == 0 or framed) then
        -- The message part before the type (`Unhandled exception! `) stays in front.
        local node = exception((l:gsub("^%s+", "")), i, type_)
        roots[#roots + 1] = node
        chain = { node }
        cur = node
        framed = false
      else
        add(cur, { kind = "text", label = (l:gsub("^%s+", "")), line = i })
      end
    end
  end

  -- Fold foreign frames per exception; the inner exception stays after its parent's rows.
  for node, rows in pairs(items) do
    node.children = fold_frames(rows)
  end
  -- Frames before any exception head (a trace without its message) fold the same way.
  return fold_frames(roots)
end

return M
