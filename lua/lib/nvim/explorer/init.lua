---@module 'lib.nvim.explorer'
---@brief File-explorer adapters: which explorer owns a buffer, which path is under the cursor, how to reload, who can show a path.
---@description
--- A registry of explorer adapters (neo-tree, NvimTree, netrw, oil built in) on `lib.nvim.registry`, so a plugin
--- that reacts to "the file under the cursor in whatever explorer is open" or "the tree changed on disk" asks
--- here instead of branching on `filetype` itself.
---
---   local explorer = require("lib.nvim.explorer")
---   explorer.current()          --> "oil" (name of the adapter that owns the current buffer) or nil
---   explorer.current_path()     --> "C:/proj/src/a.lua" or nil
---   explorer.reload_all()       --> { "nvim-tree" } (the adapters that reloaded)
---   explorer.reveal(path)       --> true, "filetree" (the explorer that opened with its cursor on the path)
---   explorer.register({ name = "mine", filetypes = { "mine" }, current_path = function(buf) ... end })
---
--- Every call is soft: a missing plugin means "not recognised" (`nil` / `false`), never an error, and an adapter
--- that raises is skipped. Not a tree data structure (`lib.nvim.tree`) and not neo-tree internals
--- (`lib.nvim.neotree`); this module only answers detection, path, reload and reveal.

local registry = require("lib.nvim.registry")

local M = {}

---@class Lib.Explorer.Adapter
---@field name string                                       # Unique key; registering the same name replaces it.
---@field filetypes? string[]                               # Buffers with one of these filetypes belong to it.
---@field detect? fun(buf: integer): boolean                # Overrides `filetypes` when the filetype is not enough.
---@field module? string                                    # Plugin module; `reload` only runs once it is loaded.
---@field current_path? fun(buf: integer): string|nil       # Path under the cursor of an explorer buffer.
---@field reload? fun()                                     # Re-read the tree from disk.
---@field reveal? fun(path: string): boolean                # Show the explorer with its cursor on `path` (absolute); false when it cannot.

---@param path string
---@param name string
---@return string
local function join(path, name)
  local sep = (path:sub(-1) == "/" or path:sub(-1) == "\\") and "" or "/"
  return path .. sep .. name
end

local NETRW_LONG, NETRW_WIDE, NETRW_TREE = 1, 2, 3

---The part of `line` in the display cells `from` .. `from + width - 1`.
---@param line string
---@param from integer 0-based
---@param width integer
---@return string
local function cells(line, from, width)
  local out, at = {}, 0
  for _, char in ipairs(vim.fn.split(line, "\\zs")) do
    if at >= from and at < from + width then
      out[#out + 1] = char
    end
    at = at + vim.fn.strdisplaywidth(char)
  end
  return table.concat(out)
end

---A long listing line is `name  size time`, and a name may hold two blanks itself: the longest leading part
---that is an entry of `dir` wins over the cut at the first two blanks, which is all netrw does.
---@param line string
---@param dir string
---@return string
local function long_entry(line, dir)
  local uv = vim.uv or vim.loop
  local found
  local from = 1
  while true do
    local first, last = line:find("  +", from)
    if not first then
      break
    end
    local name = line:sub(1, first - 1)
    if uv.fs_lstat(join(dir, (name:gsub("[@*]$", "")))) then
      found = name
    end
    from = last + 1
  end
  return found or (line:gsub("  .*$", ""))
end

---A line of the tree style as its depth (one bar per level) and the entry behind the bars.
---@param line string
---@return integer depth
---@return string entry
local function tree_line(line)
  local depth, found = 0, 1
  while found > 0 do
    line, found = line:gsub("^| ", "")
    if found == 0 then
      line, found = line:gsub("^│ ", "")
    end
    depth = depth + found
  end
  return depth, line
end

---The folders of the tree style that hold the entry at `depth` on the cursor line, as `"a/b/"`: going up,
---the next line one level less deep is the parent. The listed directory itself (depth 0) is not among them.
---@param depth integer
---@return string
local function tree_parents(depth)
  local out, want = "", depth - 1
  local lnum = vim.fn.line(".") - 1
  while want > 0 and lnum > 0 do
    local at, entry = tree_line(vim.fn.getline(lnum))
    if at == want and entry:sub(-1) == "/" then
      out, want = entry .. out, want - 1
    end
    lnum = lnum - 1
  end
  return out
end

---The entry the cursor names in a netrw listing, read the way netrw reads it itself (`s:NetrwGetWord`):
---`<cfile>` stops at a space. Nil on the banner, where the line is no entry. In the tree style the entry
---carries the folders above it, and the line of the listed directory itself is `""`.
---@param buf integer
---@param dir string
---@return string|nil
local function netrw_entry(buf, dir)
  local banner = vim.w.netrw_bannercnt
  if type(banner) == "number" and vim.fn.line(".") < banner then
    return nil
  end
  local style = vim.w.netrw_liststyle or vim.g.netrw_liststyle
  local line = vim.api.nvim_get_current_line()
  if style == NETRW_WIDE then
    -- several names per line, each padded to the column width
    local width = vim.b[buf].netrw_cpf
    if type(width) ~= "number" or width < 1 then
      return nil
    end
    line = cells(line, math.floor(vim.fn.virtcol(".") / width) * width, width)
  elseif style == NETRW_LONG then
    line = long_entry(line, dir)
  else
    local depth = 0
    if style == NETRW_TREE then
      depth, line = tree_line(line)
      -- at depth 0 there are only "../" and the listed directory with its own name
      if depth == 0 and line ~= "../" and line:sub(-1) == "/" then
        return ""
      end
    end
    line = line:gsub("\t%s*%-%->.*$", "") -- a symlink's target
    if depth > 1 then
      line = tree_parents(depth) .. line
    end
  end
  -- netrw marks a symlink with "@" and an executable with "*"
  local name = line:gsub("%s+$", ""):gsub("@$", ""):gsub("%*$", "")
  return name
end

---@type Lib.Explorer.Adapter[]
local BUILTIN = {
  {
    name = "neo-tree",
    filetypes = { "neo-tree" },
    module = "neo-tree",
    current_path = function()
      local ok, manager = pcall(require, "neo-tree.sources.manager")
      if not ok then
        return nil
      end
      local state = manager.get_state_for_window()
      local node = state and state.tree and state.tree:get_node()
      return node and node:get_id() or nil
    end,
    reload = function()
      require("neo-tree.sources.manager").refresh("filesystem")
    end,
  },
  {
    name = "nvim-tree",
    filetypes = { "NvimTree" },
    module = "nvim-tree",
    current_path = function()
      local ok, api = pcall(require, "nvim-tree.api")
      if not ok then
        return nil
      end
      local node = api.tree.get_node_under_cursor()
      return node and node.absolute_path or nil
    end,
    reload = function()
      require("nvim-tree.api").tree.reload()
    end,
  },
  {
    name = "netrw",
    filetypes = { "netrw" },
    current_path = function(buf)
      local dir = vim.b[buf].netrw_curdir
      if type(dir) ~= "string" or dir == "" then
        return nil
      end
      -- the tree style lists from its top directory, while netrw moves b:netrw_curdir around inside it
      local top = vim.w.netrw_treetop
      if
        (vim.w.netrw_liststyle or vim.g.netrw_liststyle) == NETRW_TREE and type(top) == "string"
      then
        dir = top
      end
      local entry = netrw_entry(buf, dir)
      local file = entry or vim.fn.expand("<cfile>")
      if file ~= "" or entry == "" then
        return join(dir, file)
      end
      return nil
    end,
    -- no reload: netrw re-reads a directory each time its buffer is entered.
  },
  {
    name = "oil",
    filetypes = { "oil" },
    module = "oil",
    current_path = function()
      local ok, oil = pcall(require, "oil")
      if not ok then
        return nil
      end
      local dir, entry = oil.get_current_dir(), oil.get_cursor_entry()
      if dir and entry and entry.name then
        return join(dir, entry.name)
      end
      return nil
    end,
    -- oil's refresh acts on the current buffer (and may ask about unsaved edits): only
    -- from an oil buffer. Elsewhere oil watches the disk itself.
    reload = function()
      if vim.bo.filetype == "oil" then
        require("oil.actions").refresh.callback()
      end
    end,
  },
}

local adapters = registry.new({
  name = "explorer",
  validate = function(_, adapter)
    if type(adapter) ~= "table" or type(adapter.name) ~= "string" or adapter.name == "" then
      return false, "an explorer adapter needs a name"
    end
    if adapter.filetypes == nil and adapter.detect == nil then
      return false, "an explorer adapter needs filetypes or detect"
    end
    return true
  end,
  loader = function()
    for _, adapter in ipairs(BUILTIN) do
      M.register(adapter)
    end
  end,
})

---Register an explorer adapter (replaces one of the same name, keeping its position).
---@param adapter Lib.Explorer.Adapter
---@return nil
function M.register(adapter)
  vim.validate("adapter", adapter, "table")
  adapters:register(adapter.name, adapter)
end

---Remove an adapter by name.
---@param name string
---@return boolean removed
function M.unregister(name)
  return adapters:unregister(name)
end

---Every adapter, in registration order.
---@return Lib.Explorer.Adapter[]
function M.adapters()
  return adapters:all()
end

---Back to the four built-in adapters (tests).
---@return nil
function M.reset()
  adapters:reset()
end

---@param adapter Lib.Explorer.Adapter
---@param buf integer
---@return boolean
local function owns(adapter, buf)
  if adapter.detect then
    local ok, res = pcall(adapter.detect, buf)
    return ok and res == true
  end
  local ft = vim.bo[buf].filetype
  return vim.tbl_contains(adapter.filetypes or {}, ft)
end

---The adapter that owns `buf` (default: the current buffer), or nil.
---@param buf? integer
---@return Lib.Explorer.Adapter|nil
function M.detect(buf)
  if buf == nil or buf == 0 then
    buf = vim.api.nvim_get_current_buf()
  end
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  for _, adapter in ipairs(M.adapters()) do
    if owns(adapter, buf) then
      return adapter
    end
  end
  return nil
end

---Name of the explorer that owns `buf`, or nil when it is not an explorer buffer.
---@param buf? integer
---@return string|nil
function M.current(buf)
  local adapter = M.detect(buf)
  return adapter and adapter.name or nil
end

---Path under the cursor when `buf` (default: current) is an explorer buffer shown in a window, else nil.
---@param buf? integer
---@return string|nil
function M.current_path(buf)
  if buf == nil or buf == 0 then
    buf = vim.api.nvim_get_current_buf()
  end
  local adapter = M.detect(buf)
  if not adapter or not adapter.current_path then
    return nil
  end
  -- The adapters read the cursor of the *current* window: run them in a window that shows `buf`.
  local win = vim.api.nvim_get_current_buf() == buf and vim.api.nvim_get_current_win()
    or vim.fn.win_findbuf(buf)[1]
  if not win then
    return nil
  end
  local ok, path = pcall(vim.api.nvim_win_call, win, function()
    return adapter.current_path(buf)
  end)
  if ok and type(path) == "string" and path ~= "" then
    return path
  end
  return nil
end

---The adapters that can show a path right now: they carry `reveal`, and their plugin is loaded.
---@return Lib.Explorer.Adapter[]
local function revealers()
  local out = {}
  for _, adapter in ipairs(M.adapters()) do
    local active = adapter.module == nil or package.loaded[adapter.module] ~= nil
    if active and type(adapter.reveal) == "function" then
      out[#out + 1] = adapter
    end
  end
  return out
end

---Is there an explorer that can show a path? None of the built-ins can: a tree plugin says so by
---registering `reveal`. For a caller that offers "show in tree" only where it would do something.
---@return boolean
function M.can_reveal()
  return #revealers() > 0
end

---Show `path` in an explorer: it opens if it has to, and its cursor lands on the path. The adapters that
---can are asked in registration order; the first that answers true wins. One that raises or answers
---false is skipped.
---@param path string  Absolute path of a file or directory.
---@return boolean shown
---@return string|nil name  The adapter that showed it.
function M.reveal(path)
  if type(path) ~= "string" or path == "" then
    return false, nil
  end
  for _, adapter in ipairs(revealers()) do
    local ok, shown = pcall(adapter.reveal, path)
    if ok and shown == true then
      return true, adapter.name
    end
  end
  return false, nil
end

---Reload every explorer whose plugin is loaded. A failing adapter does not stop the others.
---@return string[] reloaded # Adapter names whose reload ran without error.
function M.reload_all()
  local done = {}
  for _, adapter in ipairs(M.adapters()) do
    local active = adapter.module == nil or package.loaded[adapter.module] ~= nil
    if adapter.reload and active and pcall(adapter.reload) then
      done[#done + 1] = adapter.name
    end
  end
  return done
end

return M
