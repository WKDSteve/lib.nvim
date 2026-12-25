---@module 'lib.nvim.fs.open.ask_program'
--- Asks before the system's handler runs a program that is named by the text of a buffer.
---
--- `lib.nvim.fs.open.is_program` knows which files the system runs instead of showing them. The question
--- names the full path, starts on "No" and ignores keys typed before it was there (`dialog.yesno`,
--- `unprompted`). For a file the user picked there is nothing to ask: such callers do not come here.
---
--- A path on another computer (`lib.nvim.fs.foreign_host`) is asked about first, with the name of the computer: on
--- Windows the look at the file already signs in there. Not asked: a computer the user works on, and `//x/y` where it
--- is an ordinary path (Linux, macOS, WSL).

local literal = require("lib.nvim.fs.literal")

local uv = vim.uv or vim.loop

---@param path string
---@return string
local function absolute(path)
  if path:match("^[/\\]") or path:match("^%a:[/\\]") then
    return path
  end
  return (uv.cwd() or ".") .. "/" .. path
end

---@class Lib.Fs.AskProgram.Opts
---@field own? string[]  Paths on the computers the user works on; default: the current file and the working directory
---@field system? "windows"|"wsl"|"other"  Default: the one Neovim runs on
---@field host_asked? boolean  The user has said yes to the computer of this very path already

---@return "windows"|"wsl"|"other"
local function current_system()
  if require("lib.nvim.cross.platform.is_wsl")() then
    return "wsl"
  end
  return require("lib.nvim.cross.platform.is_windows")() and "windows" or "other"
end

---Whether a look at `path`, or the opener that gets it, can reach the computer it names.
---@param path string
---@param system "windows"|"wsl"|"other"
---@return boolean
local function leaves(path, system)
  if system == "windows" then
    return true
  end
  local uri = path:match("^[Ff][Ii][Ll][Ee]:(.*)$")
  if system == "wsl" then
    -- An address goes to Windows as it is. A path is one of Linux, and `cross.open_default` has `wslpath` rewrite it.
    -- One that is not there cannot be: `xdg-open` gets the text as it is, and may be a way to a program of Windows.
    return uri ~= nil or not uv.fs_stat(path)
  end
  -- `//x/y` is an ordinary path, also behind `file:`; only the place for a computer names one
  return uri ~= nil and uri:find("^[/\\][/\\][^/\\]") ~= nil
end

---The computer `path` is on when it is none the user works on or said yes to.
---@param path string
---@param opts Lib.Fs.AskProgram.Opts
---@return string|nil host  `""`: another one, but not clear which
local function other_computer(path, opts)
  if opts.host_asked then
    return nil
  end
  local foreign_host = require("lib.nvim.fs.foreign_host")
  local host = foreign_host(path)
  if not host or not leaves(path, opts.system or current_system()) then
    return nil
  end
  -- an unclear one is nobody's own
  if host ~= "" then
    for _, own in ipairs(opts.own or { vim.api.nvim_buf_get_name(0), uv.cwd() or "" }) do
      if foreign_host(own) == host then
        return nil
      end
    end
  end
  return host
end

---@param question string
---@param label string
---@param names string  The path, for the message when nobody can be asked
---@param title string
---@param warn? fun(message: string)
---@param yes fun()
---@return boolean|nil  nil while the question is open; false when nobody can be asked
local function ask(question, label, names, title, warn, yes)
  if #vim.api.nvim_list_uis() == 0 then
    warn = warn or require("lib.nvim.notify").create("[lib.nvim.fs.open]").warn
    warn("not started, nobody can be asked: " .. names)
    return false
  end
  require("lib.nvim.ui.dialog").yesno(question, label, function(answer)
    if answer then
      yes()
    end
  end, { unprompted = true, kind = "warn", title = title })
  return nil
end

---@param path string
---@param open fun(): boolean
---@param warn? fun(message: string)
---@return boolean|nil
local function ask_program(path, open, warn)
  local stat = uv.fs_stat(path)
  -- `example.com` or `https://example.com/a.exe`: an address, unless a file is called that
  if not stat and (path:match("^%a[%w+.-]+:") or path:match("^www%.")) then
    return open()
  end
  if not require("lib.nvim.fs.open.is_program").path(path) then
    return open()
  end

  local full = absolute(path)
  local names = vim.fn.strtrans(full)
  local real = stat and uv.fs_realpath(path)
  if real and literal.normalize(real) ~= literal.normalize(full) then
    names = names .. "\nwhich is\n" .. vim.fn.strtrans(real)
  end
  return ask(
    "The system runs this file instead of showing it:\n" .. names .. "\nStart it?",
    "start it",
    names,
    "Start a program",
    warn,
    open
  )
end

---Call `open`: at once for a file that is only shown, after a yes for one the system would run or one on another
---computer. Nothing looks at the latter before the answer.
---@param path string  A path as it is on disk; a web address is passed through
---@param open fun(): boolean
---@param warn? fun(message: string)  Says why nothing was started; default: a notification of lib.nvim
---@param opts? Lib.Fs.AskProgram.Opts
---@return boolean|nil ok  what `open` returned; nil while the question is open; false when nobody can be asked
return function(path, open, warn, opts)
  local host = other_computer(path, opts or {})
  if not host then
    return ask_program(path, open, warn)
  end
  local names = vim.fn.strtrans(path)
  local computer = host ~= "" and vim.fn.strtrans(host) or "(its name is not clear)"
  return ask(
    ("This is on another computer: %s\n%s\nConnect to it and open the file?"):format(
      computer,
      names
    ),
    "connect",
    names,
    "Another computer",
    warn,
    function()
      -- whether it is a program shows only now
      ask_program(path, open, warn)
    end
  )
end
