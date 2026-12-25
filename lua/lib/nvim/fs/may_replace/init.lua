---@module 'lib.nvim.fs.may_replace'
--- Whether a state file may be written again without losing what it holds.
---
--- A plugin that rewrites a whole file it owns asks this first. A file that is there but does not decode is copied
--- beside itself (`lib.nvim.fs.quarantine`: `<path>.corrupt`, `.corrupt.2`, …) before the answer is yes. Whenever
--- there is doubt, the answer is no and the file stays as it is:
---
---   * it cannot be looked up (any error but `ENOENT`), opened or read, or the read returns fewer bytes than the
---     file has
---   * something else sits on the name: a folder, a device, a link that leads nowhere
---   * `decodes` raises
---   * the copy of a broken file cannot be made
---
--- A missing or empty file may be written: there is nothing to lose.
---
--- `decodes` gets the bytes as they are, BOM included, and must answer like the reader of the file does: a BOM is
--- stripped only when that reader strips it. Anything but `true` means "broken", which costs a copy, never data.
---
--- It judges the file as it is now. A caller whose own load failed to read it must remember that and not write what
--- it holds in memory over a file that has become readable since.
---
--- It never raises; bad arguments are answered with a no.
---
---```lua
--- local may_replace = require("lib.nvim.fs.may_replace")
--- local safe, backup, err = may_replace(path, function(raw)
---   return type(require("lib.nvim.json").decode(raw)) == "table"
--- end)
--- if safe then
---   -- write the fresh file; `backup` names the copy of a broken one
--- end
---```

local quarantine = require("lib.nvim.fs.quarantine")

local uv = vim.uv or vim.loop

---@param path string
---@return string|nil raw
---@return string|nil err
local function read_all(path)
  local fh, open_err = io.open(path, "rb")
  if not fh then
    return nil, tostring(open_err)
  end
  local ok, raw, read_err = pcall(function()
    return fh:read("*a")
  end)
  fh:close()
  if not ok then
    return nil, tostring(raw)
  end
  if not raw then
    return nil, tostring(read_err)
  end
  return raw
end

---@param path string  # the file the caller is about to replace
---@param decodes fun(raw: string): boolean  # whether these bytes are a file of this kind
---@return boolean safe  # `true`: the file may be written
---@return string|nil backup  # set when the file was broken: the file that now holds its bytes
---@return string|nil err  # set when it may not be written
return function(path, decodes)
  if type(path) ~= "string" or type(decodes) ~= "function" then
    return false, nil, "invalid arguments: a path and a decodes function are needed"
  end
  if path == "" or path:find("\0", 1, true) or path:find("[/\\]$") then
    return false, nil, "invalid arguments: the path names no file"
  end

  local stat, stat_err, code = uv.fs_stat(path)
  if not stat then
    if code ~= "ENOENT" then
      return false, nil, tostring(stat_err)
    end
    local link, link_err, link_code = uv.fs_lstat(path)
    if link then
      return false, nil, "a link that leads nowhere: " .. path
    end
    if link_code ~= "ENOENT" then
      return false, nil, tostring(link_err)
    end
    return true
  end
  if stat.type ~= "file" then
    return false, nil, "not a file: " .. path
  end

  local raw, read_err = read_all(path)
  if not raw then
    return false, nil, read_err
  end
  if #raw < stat.size then
    return false, nil, ("short read: %d of %d bytes of %s"):format(#raw, stat.size, path)
  end
  if raw == "" then
    return true
  end

  local ran, decoded = pcall(decodes, raw)
  if not ran then
    return false, nil, "decodes failed: " .. tostring(decoded)
  end
  if decoded == true then
    return true
  end

  local backup, ok, err = quarantine(path, raw)
  if not ok then
    return false, nil, tostring(err)
  end
  return true, backup
end
