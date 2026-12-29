---@module 'lib.nvim.fs.open.ask_program'
--- Asks before the system's handler runs a program that is named by the text of a buffer.
---
--- `lib.nvim.fs.open.is_program` knows which files the system runs instead of showing them. The question
--- names the full path, starts on "No" and ignores keys typed before it was there (`dialog.yesno`,
--- `unprompted`). For a file the user picked there is nothing to ask: such callers do not come here.
---
--- A path on another computer (`lib.nvim.fs.foreign_host`) is asked about first, with the name of the computer: on
--- Windows the look at the file already signs in there. Not asked: a computer the user works on, and `//x/y` where it
--- is an ordinary path (Linux, macOS, WSL), and `file://localhost/x`, which is on this one.
---
--- A `file:` address is asked about like the path it stands for; `open` still gets nothing but its own call.
---
--- The handler of Windows takes `url:` off the front and opens what is left, so both questions are about what is left:
--- `url:\\server\share\x.exe` and `url:C:\dir\x.exe` are asked about like the paths. From WSL the handler gets the
--- whole text, so there the computer in what is left is asked about even where Linux has a file of that name.
---
--- Windows may make another name of a path than what stands there: `%ComSpec%`, `%LOGONSERVER%\share`, and behind
--- `url:` a name without an extension (`url:calc`). Nothing here can say what that runs, so it is asked about as
--- unclear, on Windows and from WSL.
---
--- An address of any other scheme (`ms-settings:`, `vscode:`, `ssh:`, ...) goes to the program the system has for it,
--- with what the text says as its argument. It is asked about as unclear on every system. Only `http://`, `https://`,
--- `mailto:` and `www.` addresses that are written in full, with nothing in front, are opened at once.

local literal = require("lib.nvim.fs.literal")

local as_file = require("lib.nvim.uri").as_file
local uv = vim.uv or vim.loop

---@param path string
---@return string
local function absolute(path)
  if path:match("^[/\\]") or path:match("^%a:[/\\]") then
    return path
  end
  return (uv.cwd() or ".") .. "/" .. path
end

---`text` from its first ASCII letter on, in lower case, without `url:` prefixes: what a handler that drops quotes,
---"<", a byte order mark or a no-break space in front may read. Taking too much off only asks more often.
---@param text string
---@return string
local function bare_address(text)
  local rest = text:gsub("^[^A-Za-z]+", ""):lower()
  while rest:find("^url:") do
    rest = rest:sub(5):gsub("^[^a-z]+", "")
  end
  return rest
end

---Whether `text` is an address that is never looked at as a path. Windows takes `..` out of a name by its text alone:
---"file:///C:/x/calc.exe#/../../README.md" is there as a file, while the handler gets the address. A name with a colon
---is only a stream there (`name:stream`), and the handler reads it as an address too. From WSL a file of Linux may be
---called that.
---Elsewhere only `scheme://` and a scheme with a `..` step are no path: a folder "vscode:" beside the document must not
---hide the address.
---@param text string
---@param system "windows"|"wsl"|"other"
---@return boolean
local function never_a_path(text, system)
  if system == "other" then
    return text:find("^%a[%w+.-]+://") ~= nil
      or (text:find("^%a[%w+.-]+:") ~= nil and (text .. "/"):find("/%.%./") ~= nil)
  end
  local bare = text:gsub("^[^A-Za-z]+", ""):lower()
  if not bare:find("^%a[%w+.-]+:") then
    return false
  end
  return (system == "windows" and text:find("^%a[%w+.-]+:") ~= nil)
    or bare:find("^file:") ~= nil
    or bare:find("^url:") ~= nil
    or bare:find("://", 1, true) ~= nil
    or bare:find("..", 1, true) ~= nil
end

---What the system opens for `text`: without the `url:` prefixes, and without the blanks and quotes a handler may
---drop with them. A text without such a prefix comes back as it is. Taking too much off only asks more often.
---@param text string
---@return string
local function behind_url(text)
  local rest = text:match("^[%s%c]*(.*)$")
  if not rest:find("^[Uu][Rr][Ll]:") then
    return text
  end
  repeat
    rest = rest:sub(5):match("^[%s%c\"']*(.*)$")
  until not rest:find("^[Uu][Rr][Ll]:")
  return (rest:gsub("[%s\"']+$", ""))
end

---Whether Windows may open something else than the name that stands in `path`: a `%NAME%` it expands, or, behind
---`url:`, a name without an extension, which it looks up with those of programs. An address is not a path: its `%20`
---is no variable.
---@param path string
---@param cut boolean  `url:` was taken off it
---@param system "windows"|"wsl"|"other"
---@return boolean
local function renamed(path, cut, system)
  if system == "other" or path:find("^%a[%w+.-]+:") or path:find("^www%.") then
    return false
  end
  if path:find("%%[^%%/\\]+%%") then
    return true
  end
  local name = path:match("[^/\\]*$")
  return cut and name ~= "" and not name:find("%.[^.]+$")
end

---Whether a handler may read a scheme at the start of `text`. A handler of Windows may drop quotes and other signs in
---front of it, any handler a blank. With a separator, a dot or a digit in front it is a path.
---@param text string
---@param system "windows"|"wsl"|"other"
---@return boolean
local function has_scheme(text, system)
  local front = system == "other" and "^[%s%c]*" or "^[^%w/\\.~]*"
  return text:gsub(front, "", 1):find("^%a[%w+.-]+:") ~= nil
end

---What `path` is as an address, when no file is called that: "web" may be opened at once, "unclear" is up to the
---system, "control" holds a control character. nil: it is a path.
---@param path string
---@param given string  The text `open` gets; not `path` when `url:` was taken off it
---@param cut boolean  `url:` was taken off
---@param system "windows"|"wsl"|"other"
---@return "web"|"unclear"|"control"|nil
local function address_kind(path, given, cut, system)
  local lower = path:lower()
  local kind
  if path:find("^www%.") then
    -- Nothing but a host and a port: `www.a:b@host` is on another host, and so may be a sign that looks like an `@`.
    -- With a backslash or a `..` step Windows may read a path in it.
    local host = path:match("^[^/?#]*"):gsub(":%d+$", "")
    local plain = host:find("^[%w._-]+$")
    local steps = path:find("\\", 1, true) or (path .. "/"):find("/%.%.[/?#]")
    kind = plain and not steps and "web" or "unclear"
  elseif lower:find("^https?://") or lower:find("^mailto:") then
    kind = "web"
  elseif has_scheme(path, system) then
    kind = "unclear"
  elseif path:find("[$%%]") then
    -- `cross.open_default` puts in the value of a variable: "${EMPTY}vscode:x"
    kind = has_scheme(require("lib.nvim.cross.fs.expand_path")(path), system) and "unclear" or nil
  end
  -- only Windows takes `url:` off; elsewhere it is a scheme like any other
  if cut and (kind or system == "other") then
    kind = "unclear"
  end
  return kind and given:find("%c") and "control" or kind
end

---@class Lib.Fs.AskProgram.Opts
---@field own? string[]  Paths on the computers the user works on; default: the current file and the working directory
---@field system? "windows"|"wsl"|"other"  Default: the one Neovim runs on
---@field computer_only? boolean  Only ask about the computer: what gets the file shows it and runs nothing (a browser)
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
---@param address string|nil  The `file:` address in it
---@param system "windows"|"wsl"|"other"
---@param cut boolean  `url:` was taken off `path`; `open` still gets the text with it
---@return boolean
local function leaves(path, address, system, cut)
  if system == "windows" then
    return true
  end
  if system == "wsl" then
    -- An address goes to Windows as it is. A path is one of Linux, and `cross.open_default` has `wslpath` rewrite it.
    -- One that is not there cannot be: `xdg-open` gets the text as it is, and may be a way to a program of Windows.
    -- The same holds for a text with `url:` in front, whatever Linux has under the rest of it.
    return cut or address ~= nil or never_a_path(path, system) or not uv.fs_stat(path)
  end
  -- `//x/y` is an ordinary path, also behind `file:`; only the place for a computer names one
  return address ~= nil and address:find("^file:[/\\][/\\][^/\\]") ~= nil
end

---What an address has behind `localhost` where its computer belongs, as an address; nil for any other.
---@param address string  From `as_file`
---@return string|nil
local function behind_localhost(address)
  local rest = address:lower():match("^file:[/\\][/\\]localhost([/\\].*)$")
  return rest and "file:" .. rest
end

---Whether an address names this computer as `localhost`: a handler takes the name off and has a path of this computer
---left. Not when another one can follow (`file://localhost//server/x`), and not `//localhost/c$`, which is a share.
---@param address string|nil  From `as_file`
---@param system "windows"|"wsl"|"other"
---@return boolean
local function on_localhost(address, system)
  local rest = address and behind_localhost(address)
  return rest ~= nil
    and not require("lib.nvim.fs.foreign_host")(rest)
    and require("lib.nvim.fs.open.is_program").link(address, system) ~= "names another computer"
end

---The computer `path` is on when it is none the user works on or said yes to.
---@param path string
---@param opts Lib.Fs.AskProgram.Opts
---@param system "windows"|"wsl"|"other"
---@param cut boolean  As in `leaves`
---@return string|nil host  `""`: another one, but not clear which
local function other_computer(path, opts, system, cut)
  if opts.host_asked then
    return nil
  end
  local foreign_host = require("lib.nvim.fs.foreign_host")
  local host, address = foreign_host(path), as_file(path)
  if not host or not leaves(path, address, system, cut) or on_localhost(address, system) then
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

---@param warn? fun(message: string)
---@param message string
---@return false
local function refuse(warn, message)
  warn = warn or require("lib.nvim.notify").create("[lib.nvim.fs.open]").warn
  warn(message)
  return false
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
    return refuse(warn, "not started, nobody can be asked: " .. names)
  end
  require("lib.nvim.ui.dialog").yesno(question, label, function(answer)
    if answer then
      yes()
    end
  end, { unprompted = true, kind = "warn", title = title })
  return nil
end

---The program a `file:` address names, as a path; the address itself when no path says it.
---@param address string  From `as_file`
---@param system "windows"|"wsl"|"other"
---@return string|nil program
---@return boolean|nil unclear  It cannot be said what the address names
local function program_in(address, system)
  local is_program = require("lib.nvim.fs.open.is_program")
  local foreign_host = require("lib.nvim.fs.foreign_host")
  local host = foreign_host(address)
  local why = is_program.link(address, system)
  if why == "names another computer" then
    -- a system may get to it by a way `foreign_host` does not take: escaped twice, or behind `localhost`
    local rest = behind_localhost(address)
    if not host or (rest and foreign_host(rest)) then
      return address, true
    end
    -- the user has agreed to that one: only the rest is judged here
    why = is_program.link((address:gsub("^(%a+:)[/\\]*[^/\\]*", "%1//", 1)), system)
  end
  if why == "contains a control character" then
    return address, true
  end
  -- what follows a `#` or `?` may be part of the name
  local whole = address:gsub("#", "%%23"):gsub("?", "%%3F")
  for _, form in ipairs({ address, whole }) do
    local converted, name = pcall(require("lib.nvim.uri").to_fname, form)
    if not converted then
      return address, true
    end
    -- `file:////server/x`: the conversion leaves one separator
    if host and not foreign_host(name) and foreign_host("/" .. name) == host then
      name = "/" .. name
    end
    local on = foreign_host(name)
    if on and on ~= host then
      return address, true -- not the computer the user was asked about
    end
    if is_program.path(name, system) then
      return name
    end
  end
  return why == "names a program" and address or nil
end

---The programs the user has just said yes to, while `open` runs: a caller that asks from there as well is not a reason
---to ask twice.
---@type table<string, true>
local agreed = {}

---What a yes is remembered under. Two places never share a key; one place written in two ways may have two, and is
---then asked about once more: on Windows only the kind of separator does not count.
---
---The key holds the text, what it is read against (the working directory for a relative path, its drive for one that
---starts at the root of "the current drive"), and what a link led to.
---@param program string  A path, or the address when no path says what it names
---@param address string|nil  The `file:` address
---@param real string|nil  `fs_realpath` of the program
---@param system "windows"|"wsl"|"other"
---@return string|nil key  nil: the yes is not remembered
local function consent_key(program, address, real, system)
  local cwd = uv.cwd() or ""
  if program == address then
    return table.concat({ "address", cwd, program }, "\0")
  end
  local windows = system == "windows"
  local against = ""
  if windows then
    if program:find("^%a:") and not program:find("^%a:[/\\]") then
      return nil -- `C:name` is read against a folder of that drive, which nothing here says
    elseif program:find("^[/\\][/\\]") or program:find("^%a:") then
      against = ""
    elseif program:find("^[/\\]") then
      against = cwd:match("^%a:") or cwd:match("^[/\\][/\\][^/\\]+[/\\][^/\\]+") or cwd
    else
      against = cwd
    end
  elseif program:sub(1, 1) ~= "/" then
    against = cwd
  end
  ---@param path string
  local function spelled(path)
    -- behind `\\?\` and `\\.\` a separator is not always only a separator
    if not windows or path:find("^[/\\][/\\][?.][/\\]") then
      return path
    end
    return (path:gsub("\\", "/"))
  end
  return table.concat({ "path", spelled(against), spelled(program), spelled(real or "") }, "\0")
end

---@param path string
---@param open fun(): boolean
---@param warn? fun(message: string)
---@param system "windows"|"wsl"|"other"
---@param computer_only boolean|nil  Only ask when an address may name another computer that was not seen before
---@param cut boolean  As in `leaves`
---@param given string  The text `open` gets
---@return boolean|nil
local function ask_program(path, open, warn, system, computer_only, cut, given)
  -- outside Windows nothing takes `url:` off: what is behind it is not what is opened
  local hidden = system == "other" and path ~= given and cut
  local stat = not hidden and not never_a_path(path, system) and uv.fs_stat(path) or nil
  local address = not stat and as_file(path) or nil
  local program, unclear = path, nil
  local kind = not stat and not address and address_kind(path, given, cut, system) or nil
  if address then
    program, unclear = program_in(address, system)
    if not program or (computer_only and not unclear) then
      return open()
    end
    stat = program ~= address and uv.fs_stat(program) or nil
  elseif system ~= "other" and bare_address(path):find("^file:") then
    -- a `file:` address with something in front that `as_file` does not take off, and a handler might
    unclear = true
  elseif computer_only or kind == "web" then
    return open()
  elseif kind == "control" then
    -- `strtrans` takes no NUL
    local shown = vim.fn.strtrans((given:gsub("%z", "^@")))
    return refuse(warn, "not opened, it contains a control character: " .. shown)
  elseif kind then
    -- the whole text is what is shown and agreed to
    program, address, unclear = given, given, true
  elseif system ~= "other" and path:lower():find("^[^a-z]+url:") then
    -- `url:` behind a quote and the like: a handler that drops those opens what is behind it, a program or a share
    unclear = true
  elseif renamed(path, cut, system) then
    unclear = true
  elseif not require("lib.nvim.fs.open.is_program").path(path, system) then
    return open()
  end
  local real = stat and uv.fs_realpath(program)
  local key = consent_key(program, address, real, system)
  if key and agreed[key] then
    return open()
  end

  local full = program == address and program or absolute(program)
  local names = vim.fn.strtrans(full)
  if real and literal.normalize(real) ~= literal.normalize(full) then
    names = names .. "\nwhich is\n" .. vim.fn.strtrans(real)
  end
  local question = unclear and "It is not clear what this names, it may be a program:\n%s\nOpen it?"
    or "The system runs this file instead of showing it:\n%s\nStart it?"
  return ask(
    question:format(names),
    unclear and "open it" or "start it",
    names,
    "Start a program",
    warn,
    function()
      if key then
        agreed[key] = true
      end
      local ok, err = pcall(open)
      if key then
        agreed[key] = nil
      end
      if not ok then
        error(err, 0)
      end
    end
  )
end

---Call `open`: at once for a file that is only shown, after a yes for one the system would run or one on another
---computer, or an address whose scheme decides what runs. Nothing looks at the other computer before the answer.
---@param path string  A path as it is on disk, or an address
---@param open fun(): boolean
---@param warn? fun(message: string)  Says why nothing was started; default: a notification of lib.nvim
---@param opts? Lib.Fs.AskProgram.Opts
---@return boolean|nil ok  what `open` returned; nil while the question is open; false when nobody can be asked, or for
---an address with a control character
return function(path, open, warn, opts)
  opts = opts or {}
  local system = opts.system or current_system()
  -- judged and looked at is what the system opens; `open` keeps the text it was given. Outside Windows and WSL
  -- "url:run" is an ordinary file name: a file that is there is judged under its own name.
  -- Only a text that does start with `url:` is looked at here: nothing else is, before the questions.
  -- A `file:` address is left to `as_file`, which takes `url:` off itself. A handler of Windows may drop a blank
  -- or quote at its end, which would hide the extension here.
  local given = path
  local rest
  local cut = false
  if not as_file(path) then
    rest = behind_url(path)
    cut = rest ~= path
  elseif system ~= "other" then
    rest = path:gsub("[%s\"']+$", "")
  else
    rest = path
  end
  if rest ~= path and (system ~= "other" or not uv.fs_stat(path)) then
    path = rest
  end
  local host = other_computer(path, opts, system, cut)
  if not host then
    return ask_program(path, open, warn, system, opts.computer_only, cut, given)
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
      ask_program(path, open, warn, system, opts.computer_only, cut, given)
    end
  )
end
