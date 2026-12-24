---@module 'lib.nvim.buffer.open_literal'
--- Open a file by its real name: `:edit`, `:split`, ... where every character
--- of the path is part of the name.
---
--- `vim.cmd("edit " .. vim.fn.fnameescape(path))` does not guarantee that:
--- the argument is expanded once more by the command (`$NAME` on Windows, even
--- when escaped), and a name can hold characters that end a command line.
---
---   local open_literal = require("lib.nvim.buffer.open_literal")
---   open_literal(path)                                        -- :edit
---   open_literal(path, { cmd = "vsplit" })
---   open_literal(path, { mods = { silent = true, keepalt = true } })
---   open_literal(path, { cmd = "drop", lnum = 12, col = 0 })
---
--- * The path is a real name (a buffer name, a directory entry, the output of
---   git or rg), so nothing in it is expanded, a leading `~/` neither. What a
---   user typed or configured goes through `lib.nvim.cross.fs.expand_path`
---   first.
--- * A relative path is taken from the current directory of the window. A name
---   with a scheme (`scheme://...`) stays as it is.
--- * Errors are Neovim's own and are raised, as with `vim.cmd.edit` (E37,
---   E325, a failing autocommand); wrap the call in `pcall` where that matters.

local api = vim.api

---The commands this takes; anything else is a mistake of the caller.
local COMMANDS = {
  edit = true,
  view = true,
  split = true,
  vsplit = true,
  sview = true,
  tabedit = true,
  badd = true,
  drop = true,
}

---A name in front of which nothing of the command can be read: one that begins
---with `+` would be taken for its `+cmd` or `++opt`, so it is made absolute.
---Any other name is passed as it is (a relative one keeps its short form in the
---buffer list).
---@param path string
---@return string
local function as_argument(path)
  if path:sub(1, 1) ~= "+" then
    return path
  end
  local cwd = vim.fn.getcwd()
  if cwd == "" then -- the directory is gone
    cwd = "."
  end
  return (cwd:gsub("[/\\]$", "")) .. "/" .. path
end

---@param cmd string
---@param path string
---@param opts Lib.Buffer.OpenLiteralOpts
local function run(cmd, path, opts)
  local ok, err = pcall(api.nvim_cmd, {
    cmd = cmd,
    args = { path },
    bang = opts.bang == true,
    mods = opts.mods,
    magic = { file = false, bar = false },
  }, {})
  if not ok then
    error(err, 0) -- Neovim's message as it is, without this file's position in front
  end
end

---`:drop` itself expands patterns in its argument whatever `magic` says, so
---this does what it does: go to a window that shows the file (this tab page
---first), else `:edit` it, in a split when the current buffer has changes that
---`:edit` would refuse to leave.
---@param path string
---@param opts Lib.Buffer.OpenLiteralOpts
local function drop(path, opts)
  local wins = vim.fn.win_findbuf(vim.fn.bufadd(path))
  if #wins > 0 then
    local current, tab = api.nvim_get_current_win(), api.nvim_get_current_tabpage()
    local best = wins[1]
    for _, win in ipairs(wins) do
      if win == current then
        return
      end
      if api.nvim_win_get_tabpage(win) == tab and api.nvim_win_get_tabpage(best) ~= tab then
        best = win
      end
    end
    api.nvim_set_current_win(best)
    return
  end
  local buf = api.nvim_get_current_buf()
  local bufhidden = vim.bo[buf].bufhidden
  local stays = bufhidden == "hide" or (bufhidden == "" and vim.o.hidden)
  local stuck = vim.bo[buf].modified
    and vim.bo[buf].buftype == ""
    and not stays
    and not opts.bang
    and not (vim.o.autowrite or vim.o.autowriteall)
    and #vim.fn.win_findbuf(buf) < 2
  run(stuck and "split" or "edit", path, opts)
end

---@param path string The real name of the file or directory, absolute or relative
---@param opts? Lib.Buffer.OpenLiteralOpts
return function(path, opts)
  if type(path) ~= "string" or path == "" then
    error("open_literal: path must be a non-empty string", 2)
  end
  opts = opts or {}
  local cmd = opts.cmd or "edit"
  if not COMMANDS[cmd] then
    error("open_literal: unknown command: " .. tostring(cmd), 2)
  end

  path = as_argument(path)
  if cmd == "drop" then
    drop(path, opts)
  else
    run(cmd, path, opts)
  end

  if opts.lnum and cmd ~= "badd" then
    local lnum = math.max(1, math.min(opts.lnum, api.nvim_buf_line_count(0)))
    api.nvim_win_set_cursor(0, { lnum, math.max(0, opts.col or 0) })
  end
end
