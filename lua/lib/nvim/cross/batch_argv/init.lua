---@module 'lib.nvim.cross.batch_argv'
--- Says whether an argv may start a Windows batch file (`.cmd` / `.bat`).
---
--- Windows runs such a file through `cmd.exe /c`, which reads the whole command line again.
--- libuv (`uv.spawn`, `vim.system`, `jobstart`) quotes for the C runtime only, and only a word
--- with white space or a double quote, so `a&b.ts` reaches cmd.exe bare and `&` starts a second
--- command. No quoting is right for every batch file (`%VAR%` cannot be quoted, a batch file may
--- expand its arguments twice), so a word cmd.exe would read is refused, never quoted.
---
--- This is for argument LISTS. For a line typed into a terminal see `cross.shell_quote`.
---
--- Refused, when the program is a batch file on native Windows:
---
---   - in any word: `^ % ! & | < > "` and every control character (line break, TAB, NUL, ...);
---   - `(` or `)` in an argument libuv does not quote (no white space): inside a block of the
---     batch file it ends the block;
---   - a program path cmd.exe would split or take apart: `( ) , ; =` or a leading `@` when libuv
---     leaves it bare, `( ) @` when libuv quotes it (cmd.exe then drops the quotes);
---   - a bare program path with a blank beyond ASCII (U+00A0, U+3000, ...): cmd.exe ends the name
---     there and would run `C:/my` of `C:/my<U+00A0>tools/tool.cmd`;
---   - white space in the program path AND in an argument: with more than two quotes on the line
---     cmd.exe removes the first and the last, and the words are no longer quoted.
---
--- A program named without its folder or its extension is looked up as `vim.system` and `jobstart`
--- do it (`exepath`): `tool` starts the `tool.cmd` on PATH, so its words are held to the same rules.
--- In a fast event, where neither of the two can start anything, the name is taken as it is.
---
---   local ok, err = require("lib.nvim.cross.batch_argv").check(argv)
---   if not ok then
---     return notify.error("not started: " .. err)
---   end

local is_windows = require("lib.nvim.cross.platform.is_windows")

local M = {}

--- What cmd.exe reads in a word, quoted or not, or cannot be kept from expanding.
local ALWAYS = '[%z\1-\31\127^%%!&|<>"]'

--- UTF-8 forms longer than needed. libuv decodes them when it converts the command line to UTF-16,
--- so the bytes E0 80 A6 reach cmd.exe as `&`. No name read from a Windows disk has them.
local OVERLONG = { "[\192\193]", "\224[\128-\159]", "\240[\128-\143]" }

---@param word string
---@return boolean
local function is_overlong(word)
  for _, pattern in ipairs(OVERLONG) do
    if word:find(pattern) then
      return true
    end
  end
  return false
end

--- Blanks beyond ASCII that end the program name for cmd.exe as a space does, when libuv leaves the
--- path bare (it quotes for a space and a TAB only): U+0085, U+00A0, U+1680, U+180E, U+2000 to
--- U+200A, U+2028, U+2029, U+202F, U+205F, U+3000. Measured on Windows 11 over U+0080 to U+FFFF.
local WIDE_BLANKS = {
  "\194[\133\160]",
  "\225\154\128",
  "\225\160\142",
  "\226\128[\128-\138\168\169\175]",
  "\226\129\159",
  "\227\128\128",
}

---@param word string
---@return boolean
local function has_wide_blank(word)
  for _, pattern in ipairs(WIDE_BLANKS) do
    if word:find(pattern) then
      return true
    end
  end
  return false
end

--- Whether `program` names a batch file. Windows ignores dots and blanks at the end of a file name,
--- so `tool.cmd.` runs the same file as `tool.cmd`.
---@param program any
---@return boolean
function M.is_batch(program)
  if type(program) ~= "string" then
    return false
  end
  local name = program:gsub("[. ]+$", ""):lower()
  return name:find("%.cmd$") ~= nil or name:find("%.bat$") ~= nil
end

--- libuv's own rule for wrapping a word of a Windows command line in double quotes.
---@param word string
---@return boolean
local function quoted_by_libuv(word)
  return word == "" or word:find('[ \t"]') ~= nil
end

---@param word string
---@return string  # the word on one line, safe to show
local function shown(word)
  return (word:gsub("[%z\1-\31\127]", "?"))
end

---@param index integer
---@param word string
---@param what string
---@return false
---@return string
local function refuse(index, word, what)
  local which = index == 1 and "the program path" or ("argument %d"):format(index - 1)
  return false,
    ("cmd.exe would read %s as more than a name (%s): %s"):format(which, what, shown(word))
end

--- May these words be put, unquoted and joined with blanks, onto a line cmd.exe reads as shell
--- syntax (`cmd /c <command> <words>`)? Looks at strings only, on every system: the caller knows
--- that the line goes to cmd.exe.
---@param words any[]
---@return boolean ok
---@return string|nil err  # why they must not be used
function M.check_words(words)
  local count = 0
  for k in pairs(words) do
    if type(k) == "number" and k > count and k % 1 == 0 then
      count = k
    end
  end
  for i = 1, count do
    local word = words[i]
    if type(word) == "number" then
      word = tostring(word)
    end
    if type(word) ~= "string" then
      return false, ("argument %d is not a string"):format(i)
    end
    local found = word:match(ALWAYS) or word:match("[()]")
    if found or is_overlong(word) then
      local what = not found and "an overlong UTF-8 form"
        or (found:find("%c") and "a control character" or ("`" .. found .. "`"))
      return refuse(i + 1, word, what)
    end
  end
  return true
end

--- Where the command begins in a command line of cmd.exe: behind `/c` or `/k` and the switches
--- before it (`/d /s /c`, `/d/c`, `/v:off`). What hangs on a switch (`/cfoo`) is part of the command,
--- so such a word is the first one looked at.
---@param argv string[]
---@return integer
local function command_start(argv)
  local i = 2
  while type(argv[i]) == "string" and argv[i]:find("^/%a") do
    local rest, last = argv[i]:lower(), nil
    while rest:find("^/%a") do
      last = rest:sub(2, 2)
      rest = rest:sub(#(rest:match("^/%a:%w+") or "/x") + 1)
      if last == "c" or last == "k" then
        break
      end
    end
    if rest ~= "" then
      return i
    end
    i = i + 1
    if last == "c" or last == "k" then
      break
    end
  end
  return i
end

--- Options of `start` that take the next word.
local START_VALUE = { ["/d"] = true, ["/node"] = true, ["/affinity"] = true }

--- The word cmd.exe takes for the program. Behind `start` that is the first word that is neither an
--- option, the value of one, nor the title (the first word in quotes); options may stand on both
--- sides of the title.
---@param argv string[]
---@param first integer where the command begins
---@return integer
local function program_index(argv, first)
  if type(argv[first]) ~= "string" or argv[first]:lower() ~= "start" then
    return first
  end
  local i, titled = first + 1, false
  while type(argv[i]) == "string" do
    if argv[i]:find("^/%a") then
      i = i + (START_VALUE[argv[i]:lower()] and 2 or 1)
    elseif not titled and quoted_by_libuv(argv[i]) then
      titled = true
      i = i + 1
    else
      break
    end
  end
  return i
end

--- May `argv`, a command line for cmd.exe itself (`cmd.exe /c <word> ...`), be started? libuv puts
--- a word with white space in quotes; every other word is read as it is. Looks at strings only.
---@param argv string[] `cmd.exe`, its switches, then the words
---@return boolean ok
---@return string|nil err  # why it must not be started
function M.check_cmd(argv)
  local first = command_start(argv)
  -- cmd.exe splits the words up to the program at `,;=`
  local program = program_index(argv, first)
  for i = first, #argv do
    local word = argv[i]
    if type(word) ~= "string" then
      return false, ("argv[%d] is not a string"):format(i)
    end
    local quoted = quoted_by_libuv(word)
    if i == first and quoted then
      return refuse(i, word, "a blank in the first word: cmd.exe drops the quotes")
    end
    local found = word:match('[%z\1-\31\127%%!"]')
    if not found and not quoted then
      found = word:match("[&|<>^()]")
      if not found and i <= program then
        found = word:match("[,;=]") or word:match("^@")
      end
    end
    if found then
      return refuse(i, word, found:find("%c") and "a control character" or ("`" .. found .. "`"))
    end
    if is_overlong(word) then
      return refuse(i, word, "an overlong UTF-8 form")
    end
    if i <= program and not quoted and has_wide_blank(word) then
      return refuse(i, word, "a blank that is no ASCII space")
    end
  end
  return true
end

--- The path `vim.system` and `jobstart` start for `program`, or `program` itself.
---@param program string
---@return string
local function resolved(program)
  if program == "" then
    return program
  end
  -- a bare name is started as `cross.executable` answers it (never from the current folder)
  local executable = require("lib.nvim.cross.executable")
  -- a stand-in of that module (a spec of a consumer) may not have `program`
  local found = executable.program and executable.program(program)
  if found and found ~= program then
    return found
  end
  if vim.in_fast_event() then
    return program
  end
  local ok, path = pcall(vim.fn.exepath, program)
  return ok and type(path) == "string" and path ~= "" and path or program
end

--- May `argv` be started as it is?
---
--- `true` for everything that is no batch file, and everywhere but on native Windows. Says nothing
--- about the length: beyond about 8000 characters cmd.exe refuses the line itself (exit code 1).
---@param argv string[] Program first, every element a string
---@return boolean ok
---@return string|nil err  # why it must not be started
function M.check(argv)
  if type(argv) ~= "table" or type(argv[1]) ~= "string" then
    return false, "argv must be a list of strings"
  end
  if not is_windows() then
    return true
  end
  local program = resolved(argv[1])
  if not M.is_batch(program) then
    if not M.is_batch(argv[1]) then
      return true
    end
    program = argv[1]
  end
  -- not `#argv`: it may stop at a hole and leave the words behind it unchecked
  local count = 0
  for k in pairs(argv) do
    if type(k) == "number" and k > count and k % 1 == 0 then
      count = k
    end
  end

  local program_quoted = quoted_by_libuv(program)
  for i = 1, count do
    local word = i == 1 and program or argv[i]
    if type(word) ~= "string" then
      return false, ("argv[%d] is not a string"):format(i)
    end
    local found = word:match(ALWAYS)
    if found then
      return refuse(i, word, found:find("%c") and "a control character" or ("`" .. found .. "`"))
    end
    if is_overlong(word) then
      return refuse(i, word, "an overlong UTF-8 form")
    end
    if i == 1 then
      if program_quoted then
        found = word:match("[()@]")
      else
        found = word:match("[(),;=]") or word:match("^@")
      end
      if found then
        return refuse(i, word, "`" .. found .. "`")
      end
      if not program_quoted and has_wide_blank(word) then
        return refuse(i, word, "a blank that is no ASCII space")
      end
    elseif quoted_by_libuv(word) then
      if program_quoted then
        return refuse(i, word, "a blank in it and in the program path: cmd.exe drops the quotes")
      end
    else
      found = word:match("[()]")
      if found then
        return refuse(i, word, "`" .. found .. "`")
      end
    end
  end
  return true
end

return M
