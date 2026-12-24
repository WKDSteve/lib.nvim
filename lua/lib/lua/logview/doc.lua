---@module 'lib.lua.logview.doc'
--- Text of a log file -> `Lib.Logview.Doc`: detect the format, cut the lines
--- into entries, parse each entry, let the format pair or merge them.
---
--- A parse that raises does not take the file down: that entry falls back to its
--- raw line with a note.

local archive = require("lib.lua.logview.archive")
local entries = require("lib.lua.logview.entries")
local formats = require("lib.lua.logview.registry")
local header = require("lib.lua.logview.header")

local M = {}

---@param text string  the file's text, already UTF-8 (`encoding.to_utf8`)
---@param path string  for the format's detection and the header
---@param opts? { formats?: Lib.Logview.Format[] }  the formats to choose from (`registry.resolve` of a config's specs); default the register (`registry.list()`)
---@return Lib.Logview.Doc
function M.build(text, path, opts)
  local lines = entries.lines(text)
  local name = archive.inner_name(path)
  local format, known, confidence = formats.detect(lines, name, opts and opts.formats)

  local out = {}
  ---@type Lib.Logview.ParseCtx
  local ctx = { filename = name }
  local file_header = known and header.read(format, lines, ctx) or nil
  local report = known and format.kind == "report" and type(format.sections) == "function"
  if report then
    -- A report is cut by its own structure (titles between rules), not line by line.
    local ok, sections = pcall(format.sections, lines, ctx)
    if ok and type(sections) == "table" then
      return {
        path = path,
        format = format,
        known = known,
        confidence = confidence,
        lines = #lines,
        bytes = #text,
        entries = sections,
        header = file_header,
        report = true,
      }
    end
    -- A broken report parser leaves the file readable line by line, without
    -- claiming a header of the format that failed.
    format, known, file_header = formats.raw, false, nil
  end
  for _, raw in ipairs(entries.cut(lines, format.is_start, format.stream)) do
    if raw.orphan then
      out[#out + 1] = formats.raw.parse(raw, ctx)
    else
      local ok, e = pcall(format.parse, raw, ctx)
      if ok and type(e) == "table" then
        out[#out + 1] = e
      else
        local fallback = formats.raw.parse(raw, ctx)
        fallback.note = "parse failed: " .. tostring(e)
        out[#out + 1] = fallback
      end
    end
  end
  -- A format of the config may be wrong: its `finish` failing keeps the entries as parsed.
  if format.finish then
    local ok, finished = pcall(format.finish, out)
    if ok and type(finished) == "table" then
      out = finished
    end
  end

  return {
    path = path,
    format = format,
    known = known,
    confidence = known and confidence or nil,
    lines = #lines,
    bytes = #text,
    entries = out,
    header = file_header,
  }
end

return M
