---@module 'lib.nvim.buffer.open_background'
--- Add a file to the buffer list without creating or focusing a window.
---
--- By default the content is also loaded (`bufadd` + `bufload`), mirroring
--- Neovim's own background-open idiom. Pass `opts.load = false` to only
--- register the buffer (`bufadd` + `buflisted`), matching plain `:badd`
--- semantics for callers that must not eagerly read the file (e.g. from
--- inside a terminal float where blocking I/O would be disruptive).
---
--- The path is a real file name: only a leading `~/` stands for the home
--- folder, `~x.txt` and `$NAME.txt` are names.

---@param path string
---@return string
local function absolute(path)
  if path:find("^~/") or (path:find("^~\\") and vim.fn.has("win32") == 1) then
    path = (vim.uv.os_homedir() or "~") .. path:sub(2)
  elseif path:sub(1, 1) == "~" then
    path = "./" .. path -- `:p` reads any leading `~` as a home folder
  end
  return vim.fn.fnamemodify(path, ":p")
end

---@param path string Absolute or relative file path
---@param opts? { load?: boolean } `load` defaults to true
---@return boolean ok
---@return integer|string bufnr_or_err Buffer number on success, error message otherwise
return function(path, opts)
  opts = opts or {}
  local load = opts.load ~= false

  if type(path) ~= "string" or path == "" then
    return false, "invalid path"
  end

  local abs = absolute(path)
  if vim.fn.filereadable(abs) ~= 1 then
    return false, "file not readable: " .. abs
  end

  local bufnr = vim.fn.bufadd(abs)

  if load then
    local ok = pcall(vim.fn.bufload, bufnr)
    if not ok then
      return false, "failed to load buffer: " .. abs
    end
  end

  pcall(function()
    vim.bo[bufnr].buflisted = true
  end)

  return true, bufnr
end
