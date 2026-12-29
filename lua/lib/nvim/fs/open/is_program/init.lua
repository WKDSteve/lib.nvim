---@module 'lib.nvim.fs.open.is_program'
--- Whether opening a file with the system's handler would run it instead of showing it.
---
---   is_program.path(path)    a file on disk, or a name
---   is_program.link(target)  a `file:` link from the text of a document; nil when it may be opened
---
--- By name: the types a system runs or that point at something it runs, the same list on every
--- system (a share or a stick carries them over), on Windows and WSL a longer one with `PATHEXT`.
--- By file: on Linux and macOS a regular file with an executable bit, unless its name says document, image, sound
--- or video: those open in a viewer, and on some drives (NTFS, FAT) every file has the bit.
---
--- `link` also refuses a file on another computer: reading it already signs in there.

local uri_decode = require("lib.lua.strings.links").uri_decode -- `vim.uri_decode` is deprecated in Neovim 0.13
local uv = vim.uv or vim.loop

local M = {}

---A mark for callers: `ask_program` beside this module asks about an address of any scheme but http, https and mailto.
---nil in a lib.nvim that hands such an address to the opener without a word; a caller then has to ask or refuse itself.
---@type true
M.asks_schemes = true

---@param words string
---@return table<string, true>
local function set(words)
  local out = {}
  for word in words:gmatch("%S+") do
    out[word] = true
  end
  return out
end

local EVERYWHERE = set([[
  app appref-ms application bat cmd com command cpl desktop exe gadget hta inf jar js jse lnk msc msi msp pif ps1 reg
  scf scr sct terminal tool url vb vbe vbs workflow ws wsc wsf wsh
]])

local WINDOWS = set([[
  appinstaller appx appxbundle chm diagcab diagpkg jnlp library-ms msh msix msixbundle mst msu ps1xml psc1 psd1 psm1 py
  pyc pyw pyz pyzw search-ms settingcontent-ms shb shs theme themepack website wsb xbap xll
]])

--- Types a viewer opens, whatever the executable bit says.
local SHOWN = set([[
  csv doc docx epub htm html log md odp ods odt pdf ppt pptx rtf txt xls xlsx
  avif bmp gif heic ico jpeg jpg png svg tif tiff webp
  aac flac m4a mp3 oga ogg opus wav wma
  avi flv m4v mkv mov mp4 mpeg mpg ogv webm wmv
]])

--- Folders macOS runs; any other folder is only shown, whatever its name ends with.
local BUNDLES = set("app workflow")

---@param system? "windows"|"wsl"|"other"  Default: the one Neovim runs on
---@return boolean native
---@return boolean wsl
local function windows(system)
  if system then
    return system == "windows", system == "wsl"
  end
  local wsl = require("lib.nvim.cross.platform.is_wsl")()
  return not wsl and require("lib.nvim.cross.platform.is_windows")(), wsl
end

---The extension Windows acts on: dots and blanks at the end of a name, a separator, and a stream
---(`name:stream`) do not count.
---@param path string
---@param on_windows boolean
---@return string|nil
local function extension(path, on_windows)
  local name = path:gsub("[%s%./\\]+$", ""):match("[^/\\]*$")
  if on_windows then
    name = name:gsub("^%a:", ""):match("^[^:]*"):gsub("[%s%.]+$", "")
  end
  local ext = name:match("%.([^%.]+)$")
  return ext and ext:lower() or nil
end

---@param ext string|nil
---@param native boolean
---@param on_windows boolean
---@return boolean
local function runs(ext, native, on_windows)
  if not ext then
    return false
  end
  if EVERYWHERE[ext] or (on_windows and WINDOWS[ext]) then
    return true
  end
  if native then
    for word in (vim.env.PATHEXT or ""):lower():gmatch("[^;%s]+") do
      if word == "." .. ext then
        return true
      end
    end
  end
  return false
end

---Would the system's handler run `path`? A link is judged by its own name and by what it leads to.
---@param path string  A path as it is on disk (nothing is expanded)
---@param system? "windows"|"wsl"|"other"  Default: the one Neovim runs on
---@return boolean
function M.path(path, system)
  local native, wsl = windows(system)
  local on_windows = native or wsl
  local stat = uv.fs_stat(path)
  local folder = stat ~= nil and stat.type == "directory"
  local shown = true
  for _, name in ipairs({ path, stat and uv.fs_realpath(path) or nil }) do
    local ext = extension(name, on_windows)
    if runs(ext, native, on_windows) and (not folder or BUNDLES[ext]) then
      return true
    end
    shown = shown and SHOWN[ext or ""] == true
  end
  -- under WSL every file of a Windows drive has the bit, and Windows does not look at it
  return not on_windows
    and not shown
    and stat ~= nil
    and stat.type == "file"
    and require("bit").band(stat.mode, 73) ~= 0 -- 0111
end

---`path` without `.` and `..` segments.
---@param path string
---@return string
local function resolved(path)
  local out = {}
  local lead = path:match("^/*")
  for part in path:gmatch("[^/]+") do
    if part == ".." then
      out[#out] = nil
    elseif part ~= "." then
      out[#out + 1] = part
    end
  end
  return lead .. table.concat(out, "/")
end

---Why the address (behind `file:`) may not be opened, or nil.
---@param rest string
---@param on_windows boolean
---@param system? "windows"|"wsl"|"other"
---@return string|nil
local function refuse(rest, on_windows, system)
  if rest:find("%c") then
    return "contains a control character"
  end
  if on_windows then
    rest = rest:gsub("\\", "/")
  end
  local host, path = rest:match("^//([^/]*)(.*)$")
  if not host then
    path = rest
  elseif host:match("^%a:$") then
    path = host .. path -- file://C:/x
  elseif host ~= "" and host:lower() ~= "localhost" then
    return "names another computer"
  end
  -- "/C:/x" is the drive; two separators at the start are a share or a device path, "/??/" is one too
  if on_windows then
    if path:match("^/+%a:") then
      path = path:gsub("^/+", "")
    elseif path:match("^//") or path:match("^/%?%?/") then
      return "names another computer"
    end
  end
  return M.path(resolved(path), system) and "names a program" or nil
end

---Why the `file:` link `target`, taken from the text of a document, may not be handed to the
---system's handler. nil for every other link, and for a file it would show.
---@param target string
---@param system? "windows"|"wsl"|"other"  Default: the one Neovim runs on
---@return string|nil why  # "names a program", "names another computer", "contains a control character"
function M.link(target, system)
  local address = require("lib.nvim.uri").as_file(target)
  if not address then
    return nil
  end
  local rest = address:sub(#"file:" + 1)
  local native, wsl = windows(system)
  -- As it stands and decoded, with and without what follows a `#` or `?`: handlers differ in what
  -- they take for the name.
  local seen = {}
  for _ = 1, 4 do
    for _, form in ipairs({ rest, (rest:gsub("[?#].*$", "")) }) do
      if not seen[form] then
        seen[form] = true
        local why = refuse(form, native or wsl, system)
        if why then
          return why
        end
      end
    end
    rest = uri_decode(rest)
  end
  return nil
end

return M
