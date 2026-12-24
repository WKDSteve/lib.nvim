---@module 'lib.nvim.fs.write.to_file'
--- Synchronous, byte-exact file write: creates parent directories and
--- appends a trailing newline if the content doesn't already end with one.
---
--- Goes through `lib.nvim.fs.write.atomic` wherever a rename can stand in for the write: a full disk or a crash then
--- leaves the old file instead of an empty or half one. Links, modes and what is no plain file stay what they are.

local uv = vim.uv or vim.loop

--- Whether replacing the entry at `path` by a new file comes to the same as writing into it.
---@param path string
---@param dir string
---@return boolean
local function replaceable(path, dir)
  local lst = uv.fs_lstat(path)
  if lst and lst.type == "link" then
    path = uv.fs_realpath(path) or ""
    if path == "" then
      return false -- a dangling link: writing creates its target, a rename would take the link's place
    end
    dir = vim.fn.fnamemodify(path, ":h")
  end
  local st = uv.fs_stat(path)
  if st then
    if st.type ~= "file" then
      return false -- /dev/stdout, a pipe
    end
    if not uv.fs_access(path, "W") then
      return false -- a rename gets past the write protection, the plain write reports it
    end
    if st.nlink > 1 then
      return false -- the other names would keep the old content
    end
    -- absent on Windows, where a file has no numeric owner
    if uv.getuid and st.uid ~= uv.getuid() then
      return false -- the new file would belong to somebody else
    end
  end
  return uv.fs_access(dir, "W") == true
end

---@param path string
---@param content string
---@return boolean,string|nil
return function(path, content)
  local dir = vim.fn.fnamemodify(path, ":h")
  if dir == "" then
    return false, "Invalid directory for path: " .. path
  end
  local ok_mkdir, err_mkdir = pcall(vim.fn.mkdir, dir, "p")
  if not ok_mkdir then
    return false, "mkdir failed: " .. tostring(err_mkdir)
  end
  if content ~= "" and not content:match("\n$") then
    content = content .. "\n"
  end
  if replaceable(path, dir) then
    local ok, err = require("lib.nvim.fs.write.atomic")(path, content, { tag = "write-tmp" })
    -- On Windows a file that any program holds open cannot be replaced, but it can be written. The bytes did fit on
    -- the disk by then, so only a failed rename goes on to the plain write.
    if ok or not vim.startswith(tostring(err), "rename failed") then
      return ok, err
    end
  end
  -- Binary mode: ("w" is text mode, which on Windows silently rewrites
  -- every "\n" in `content` to "\r\n" — Lua's io library, unlike libuv's
  -- raw fs_write used by fs.write.async, honors the host platform's text
  -- translation by default.) Writes must be byte-exact and consistent
  -- across platforms, matching the async counterpart.
  local f, err = io.open(path, "wb")
  if not f then
    return false, "open failed: " .. (err or path)
  end
  -- Writes are buffered: a full disk or a read-only mount usually surfaces
  -- on close, not on write, so both results are checked before claiming
  -- the bytes are on disk.
  local ok_write, write_err = f:write(content)
  local ok_close, close_err = f:close()
  if not ok_write then
    return false, "write failed: " .. tostring(write_err or path)
  end
  if not ok_close then
    return false, "close failed: " .. tostring(close_err or path)
  end
  return true, nil
end
