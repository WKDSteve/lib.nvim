---@module 'lib.nvim.buffer.goto_file'
--- `gf` for a window that must keep its buffer: the file under the cursor opens in another window.
---
--- Neovim's own `gf` replaces the buffer of the window it is typed in. In a float or a panel that is pinned to its
--- buffer ('winfixbuf', as every float of `ui.kit` is) that ends with E1513, and without the pin the view is gone.
---
---   local goto_file = require("lib.nvim.buffer.goto_file")
---   goto_file.map(bufnr)                       -- `gf` in that buffer
---   local ok, err = goto_file.at_cursor()      -- the same, for a mapping of your own
---   goto_file.open({ path = p, lnum = 12 })    -- a file you already know
---   goto_file.focus()                          -- only the window: make one the current one that takes a file
---
--- * What is under the cursor: gopath.nvim's answer (`require("gopath").resolve`) where it is installed and names
---   something that exists; what gopath opens itself (a URL, a help subject, a commit, a picture) goes to it. Else as
---   the built-in `gf` looks: `<cfile>`, 'path', 'suffixesadd', with the line of `file:12:3`, `file(12)` and
---   `file line 12`.
--- * Where it opens: the window the view came from, else another one that shows an ordinary file, else a new split.
---   Never a pinned window, a float or a sidebar. A file with unsaved changes that may not be hidden stays, and the
---   other file gets a split.
--- * A name nothing was found for opens nothing: `false` and a text that says so.

local open_literal = require("lib.nvim.buffer.open_literal")
local find_usable = require("lib.nvim.window.find_usable")

local api, fn = vim.api, vim.fn

local M = {}

---@param path string
---@return boolean
local function there(path)
  local st = vim.uv.fs_stat(path)
  return st ~= nil and (st.type == "file" or st.type == "directory")
end

---The line (and column) that follows a file name: `:12`, `:12:3`, `(12)`, `(12,3)`, `", line 12"`.
---@param rest string
---@return integer|nil lnum
---@return integer|nil col 0-based
local function position_after(rest)
  local l, c = rest:match("^:(%d+):?(%d*)")
  if not l then
    l, c = rest:match("^%((%d+)[,:]?%s*(%d*)")
  end
  if not l then
    l = rest:match("^[\"']?,?%s+line%s+(%d+)")
  end
  if not l then
    return nil
  end
  return tonumber(l), c and c ~= "" and math.max(0, tonumber(c) - 1) or nil
end

---What stands behind `name` on the cursor line, for the occurrence the cursor is on (or the next one: `<cfile>` looks
---ahead, too).
---@param name string
---@return string
local function text_behind(name)
  local line, col = api.nvim_get_current_line(), api.nvim_win_get_cursor(0)[2] + 1
  local from = 1
  while true do
    local s, e = line:find(name, from, true)
    if not s then
      return ""
    end
    if e >= col then
      return line:sub(e + 1)
    end
    from = e + 1
  end
end

---@param name string
---@return string|nil path absolute
local function look_up(name)
  local path = require("lib.nvim.cross.fs.expand_path")(name)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  if there(path) then
    return fn.fnamemodify(path, ":p")
  end
  -- 'path' and 'suffixesadd', as `gf` has them
  local ok, found = pcall(fn.findfile, path)
  if ok and type(found) == "string" and found ~= "" then
    return fn.fnamemodify(found, ":p")
  end
  return nil
end

---As the built-in `gf` finds it.
---@return Lib.Buffer.GotoFile.Target|nil target
---@return string|nil name what was looked for
local function builtin()
  local ok, name = pcall(fn.expand, "<cfile>")
  if not ok or type(name) ~= "string" or name == "" then
    return nil, nil -- E446: no file name under the cursor
  end
  local path = look_up(name)
  if path then
    local lnum, col = position_after(text_behind(name))
    return { path = path, lnum = lnum, col = col }, name
  end
  -- With ':' or '(' in 'isfname' (Windows) the position is part of the name.
  for _, pattern in ipairs({ "^(.-)(:%d+:?%d*):?$", "^(.-)(%(%d+[,:]?%d*%)?):?$" }) do
    local bare, position = name:match(pattern)
    path = bare and bare ~= "" and look_up(bare) or nil
    if path then
      local lnum, col = position_after(position)
      return { path = path, lnum = lnum, col = col }, name
    end
  end
  return nil, name
end

---gopath.nvim's answer, if it is one to go to.
---@return Lib.Buffer.GotoFile.Target|nil
local function by_gopath()
  local ok, gopath = pcall(require, "gopath")
  if not ok or type(gopath) ~= "table" or type(gopath.resolve) ~= "function" then
    return nil
  end
  -- `shares`: the user asked for this path, so it is looked up on another computer, too.
  local resolved, res = pcall(gopath.resolve, { shares = true })
  if not resolved or type(res) ~= "table" then
    return nil
  end
  if res.kind == "url" or res.kind == "help" or res.kind == "commit" then
    return { path = res.path, gopath = res }
  end
  if type(res.path) ~= "string" or not (res.exists or res.folder) then
    return nil
  end
  local range = type(res.range) == "table" and res.range or {}
  return {
    path = res.path,
    lnum = range.line,
    col = range.col and math.max(0, range.col - 1) or nil,
    gopath = res,
  }
end

---What the cursor is on, without opening anything.
---@return Lib.Buffer.GotoFile.Target|nil target
---@return string|nil err
function M.resolve()
  local target = by_gopath()
  if target then
    return target
  end
  local found, name = builtin()
  if found then
    return found
  end
  return nil, name and ("no such file: " .. name) or "no file name under the cursor"
end

---Make a window the current one that can show another file: `opts.source_win`, else the one last used, else any other
---of this tab page with an ordinary file, else a new split (a tab page where there is no room for one). The current one stays if it is such a window.
---@param opts? Lib.Buffer.GotoFile.Opts
---@return integer win
---@return boolean made It is a new one
function M.focus(opts)
  local current = api.nvim_get_current_win()
  local win = find_usable.best_target_window({
    source_win = opts and opts.source_win or current,
    current_tab_only = true,
    switchable = true,
  })
  if win then
    if win ~= current then
      api.nvim_set_current_win(win)
    end
    return win, false
  end
  -- Split an ordinary window, not the float: the new one takes over the options of the window it is made from.
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_config(w).relative == "" then
      api.nvim_set_current_win(w)
      break
    end
  end
  if not pcall(vim.cmd.split) then
    vim.cmd.tabnew() -- E36: no room
  end
  win = api.nvim_get_current_win()
  for _, name in ipairs({ "winfixbuf", "winfixwidth", "winfixheight" }) do
    api.nvim_set_option_value(name, false, { scope = "local", win = win })
  end
  return win, true
end

---@param target Lib.Buffer.GotoFile.Target
---@return boolean handed_over gopath.nvim opened it
local function hand_over(target)
  local res = target.gopath
  if not res then
    return false
  end
  local ok, commands = pcall(require, "gopath.commands")
  if not ok or type(commands.open_result) ~= "function" then
    return false
  end
  commands.open_result(res, "edit")
  return true
end

---Open `target` in a window that takes it.
---@param target Lib.Buffer.GotoFile.Target
---@param opts? Lib.Buffer.GotoFile.Opts
---@return boolean ok
---@return string|nil err
function M.open(target, opts)
  local res = target.gopath
  if res and res.kind == "url" then
    -- goes to the browser: no window is needed, and the view stays
    if hand_over(target) then
      return true
    end
    return false, "cannot open a URL: " .. tostring(target.path)
  end

  local from = api.nvim_get_current_win()
  local win, made = M.focus(opts)

  if hand_over(target) then
    return true
  end
  if not target.path then
    return false, "nothing to open"
  end

  local at = { lnum = target.lnum, col = target.col }
  local ok, err = pcall(open_literal, target.path, at)
  if not ok and tostring(err):find("E37:", 1, true) then
    at.cmd = "split"
    ok, err = pcall(open_literal, target.path, at)
  end
  if ok then
    return true
  end
  if made and api.nvim_win_is_valid(win) then
    pcall(api.nvim_win_close, win, false)
  end
  if api.nvim_win_is_valid(from) then
    api.nvim_set_current_win(from)
  end
  return false, tostring(err)
end

---Open what is under the cursor in another window.
---@param opts? Lib.Buffer.GotoFile.Opts
---@return boolean ok
---@return string|nil err
function M.at_cursor(opts)
  local target, err = M.resolve()
  if not target then
    return false, err
  end
  return M.open(target, opts)
end

---Map `gf` in `bufnr`; what goes wrong is reported as a warning.
---@param bufnr integer
---@param opts? Lib.Buffer.GotoFile.MapOpts
function M.map(bufnr, opts)
  opts = opts or {}
  vim.keymap.set("n", opts.lhs or "gf", function()
    local ok, err = M.at_cursor(opts)
    if not ok then
      vim.notify(tostring(err), vim.log.levels.WARN)
    end
  end, {
    buffer = bufnr,
    nowait = true,
    silent = true,
    desc = opts.desc or "open the file under the cursor in another window",
  })
end

return M
