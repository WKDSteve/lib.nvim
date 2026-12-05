---@module 'lib.lua.logview.header'
--- The file header of a log: versions, `Log level`, `Release`, the components a
--- launcher loaded -- what a format reads from the first lines of a file, shown
--- once at the top of the reading copy and in the export's head.
---
--- Pure: the format's `header(lines, ctx)` answers the fields; this module bounds
--- what it sees, drops what is not a field and keeps one value per key.

local M = {}

--- Lines of the file a format's `header` sees.
M.LINES = 60

--- Fields kept (a launcher lists every component; the top ones say enough).
M.MAX_FIELDS = 12

--- Longest value kept, in bytes (a workspace path, a report date).
M.MAX_VALUE = 160

--- The header of a file: the format's fields, checked and bounded; nil without any.
---@param format Lib.Logview.Format
---@param lines string[]
---@param ctx Lib.Logview.ParseCtx
---@return Lib.Logview.HeaderField[]|nil
function M.read(format, lines, ctx)
  if type(format.header) ~= "function" then
    return nil
  end
  local head = {}
  for i = 1, math.min(#lines, M.LINES) do
    head[i] = lines[i]
  end
  local ok, fields = pcall(format.header, head, ctx)
  if not ok or type(fields) ~= "table" then
    return nil
  end
  local out, seen = {}, {}
  for _, f in ipairs(fields) do
    if
      type(f) == "table"
      and type(f.key) == "string"
      and f.key ~= ""
      and type(f.value) == "string"
      and f.value ~= ""
      and not seen[f.key]
    then
      seen[f.key] = true
      local value = f.value
      if #value > M.MAX_VALUE then
        value = value:sub(1, M.MAX_VALUE) .. "…"
      end
      out[#out + 1] = { key = f.key, value = value, src = type(f.src) == "number" and f.src or nil }
      if #out >= M.MAX_FIELDS then
        break
      end
    end
  end
  return #out > 0 and out or nil
end

--- `Release 24.2.215.0 · Log level 4` (empty without fields).
---@param fields Lib.Logview.HeaderField[]|nil
---@return string
function M.summary(fields)
  local parts = {}
  for _, f in ipairs(fields or {}) do
    parts[#parts + 1] = f.key .. " " .. f.value
  end
  return table.concat(parts, " · ")
end

return M
