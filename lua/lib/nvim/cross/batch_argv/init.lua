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
--- The program path has to be the one that is started (a resolved path, `...\tool.cmd`): a bare
--- name is not looked up here.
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

--- May `argv`, a command line for cmd.exe itself (`cmd.exe /c <word> ...`), be started? libuv puts
--- a word with white space in quotes; every other word is read as it is. Looks at strings only.
---@param argv string[] `cmd.exe`, its switches, then the words
---@return boolean ok
---@return string|nil err  # why it must not be started
function M.check_cmd(argv)
  local first = 2
  while type(argv[first]) == "string" and argv[first]:find("^/%a") do
    first = first + 1
  end
  -- `start "" program ...`: the program is the word behind the title, and cmd splits it at `,;=`
  local program = first
  if type(argv[first]) == "string" and argv[first]:lower() == "start" then
    program = argv[first + 1] == "" and first + 2 or first + 1
  end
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
      if not found and i == program then
        found = word:match("[,;=]") or word:match("^@")
      end
    end
    if found then
      return refuse(i, word, found:find("%c") and "a control character" or ("`" .. found .. "`"))
    end
    if is_overlong(word) then
      return refuse(i, word, "an overlong UTF-8 form")
    end
    if i == program and not quoted and has_wide_blank(word) then
      return refuse(i, word, "a blank that is no ASCII space")
    end
  end
  return true
end

--- May `argv` be started as it is?
---
--- `true` for everything that is no batch file, and everywhere but on native Windows.
---@param argv string[] Program first, every element a string
---@return boolean ok
---@return string|nil err  # why it must not be started
function M.check(argv)
  if type(argv) ~= "table" or type(argv[1]) ~= "string" then
    return false, "argv must be a list of strings"
  end
  if not is_windows() or not M.is_batch(argv[1]) then
    return true
  end
  -- not `#argv`: it may stop at a hole and leave the words behind it unchecked
  local count = 0
  for k in pairs(argv) do
    if type(k) == "number" and k > count and k % 1 == 0 then
      count = k
    end
  end

  local program_quoted = quoted_by_libuv(argv[1])
  for i = 1, count do
    local word = argv[i]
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
