---@module 'lib.nvim.dev._repos'
--- The folder with sibling checkouts that `duplicates`, `notify_scan` and `handrolled_scan` look through.

local M = {}

---The folders of `root` that look like a plugin (they have a `lua/`), sorted. None when `root` is not there:
---`vim.fn.readdir` would not raise then but write `E484` into `:messages`.
---@param root string
---@return string[]
function M.names(root)
  if vim.fn.isdirectory(root) == 0 then
    return {}
  end
  return vim.tbl_filter(function(name)
    return vim.fn.isdirectory(root .. "/" .. name .. "/lua") == 1
  end, vim.fn.readdir(root))
end

---The folder a scan command was given, or what to tell the user when it is not there.
---@param args string The argument of the command; empty for the working directory.
---@return string|nil root nil for the working directory, and when there is an `err`
---@return string|nil err
function M.from_args(args)
  if args == "" then
    return nil, nil
  end
  local full = vim.fn.fnamemodify(args, ":p")
  if vim.fn.isdirectory(full) == 0 then
    return nil, ("no such folder: %s"):format(full)
  end
  local root = full:gsub("[/\\]$", "")
  -- "/" and "C:/" are only folders with their slash
  return (root == "" or root:match("^%a:$")) and full or root, nil
end

return M
