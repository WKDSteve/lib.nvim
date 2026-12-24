---@module 'lib.nvim.fs.write.to_file'
--- Synchronous, byte-exact file write: creates parent directories and
--- appends a trailing newline if the content doesn't already end with one.
---
--- The write itself is `lib.nvim.fs.write.atomic`: a full disk or a crash leaves the old file instead of an empty or
--- half one. Links, modes and what is no plain file stay what they are. The bytes are written as given on every
--- platform, without the "\n" to "\r\n" of a text-mode handle on Windows.

local atomic = require("lib.nvim.fs.write.atomic")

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
  return atomic(path, content, { tag = "write-tmp" })
end
