---@module 'lib.nvim.fs.json'
--- Read/write JSON files, built on `lib.nvim.json` (encode/decode) plus
--- `lib.nvim.fs.read` and `lib.nvim.fs.write.atomic`.
---
--- Writes are atomic: the encoded content is written to a sibling temp file
--- unique per write (`<stem>.<pid>-<n>-<hrtime><ext>.tmp`, see `M.tmp_path`)
--- first, then renamed over `path`. What happens where a rename is the wrong
--- tool (hard links, a file held open on Windows) is up to `fs.write.atomic`.
---
---```lua
--- local json = require("lib.nvim.fs.json")
---
--- local ok, err = json.write("/tmp/state.json", { count = 1 })
--- local tbl, err2 = json.read("/tmp/state.json")
---```

require("lib.nvim.fs.json.@types")

local read = require("lib.nvim.fs.read")
local atomic = require("lib.nvim.fs.write.atomic")
local nvim_json = require("lib.nvim.json")
local strip_bom = require("lib.lua.strings.core").strip_bom

local uv = vim.uv or vim.loop

local M = {}

-- Per-process counter: two writes in the same nanosecond still get different names.
local seq = 0

---The temp file `M.write` stages `path` in: same directory (so the rename stays atomic), unique per process and
---call (so two writers never share one), and ending in `<ext>.tmp` like the old fixed `<path>.tmp` did, so a
---sweeper matching `*.json.tmp` still finds a write a crash left behind.
---`/d/state.json` -> `/d/state.<pid>-<n>-<hrtime>.json.tmp`; `/d/state` -> `/d/state.<pid>-<n>-<hrtime>.tmp`.
---@param path string
---@return string
function M.tmp_path(path)
  seq = seq + 1
  local unique = ("%d-%d-%d"):format(uv.os_getpid(), seq, uv.hrtime())
  -- The extension of the file name only: a dot in a directory name or a leading-dot name has none.
  local stem, ext = path:match("^(.*[^/\\])(%.[^./\\]+)$")
  if not stem then
    return ("%s.%s.tmp"):format(path, unique)
  end
  return ("%s.%s%s.tmp"):format(stem, unique, ext)
end

---Read and JSON-decode the file at `path`.
---@param path string
---@return table|nil decoded
---@return string|nil err
function M.read(path)
  local content, read_err = read(path)
  if not content then
    return nil, "read failed: " .. tostring(read_err)
  end

  -- PowerShell's `Out-File` writes a UTF-8 BOM; the decoder rejects it.
  return nvim_json.decode((strip_bom(content)))
end

---JSON-encode `tbl` and write it to `path` with a final newline, through `lib.nvim.fs.write.atomic`: a write that
---fails, and data that cannot be encoded, leave the file as it is. The parent folder is created.
---@param path string
---@param tbl table
---@return boolean ok
---@return string|nil err
function M.write(path, tbl)
  local encoded, encode_err = nvim_json.encode(tbl)
  if not encoded then
    return false, "encode failed: " .. tostring(encode_err)
  end
  local ok, err = atomic(path, encoded .. "\n", { mkdirp = true, tmp_name = M.tmp_path })
  if ok then
    return true, nil
  end
  err = tostring(err)
  if not err:find("^write failed") and not err:find("^rename failed") then
    err = "write failed: " .. err
  end
  return false, err
end

---@type Lib.Fs.Json
return M
