---@module 'lib.nvim.fs.foreign_host'
--- The other computer a path or a `file:` URI is on.
---
--- On Windows a look at `//server/share/x` connects to that computer: the editor waits for it, and
--- the account signs in there. Code that looks at a path by itself (a preview, a hover, a menu) asks
--- here first, and leaves such a path to a key of the user.
---
--- The text alone decides. Nothing is looked at, not even the system the editor runs on, so the
--- answer is the same everywhere. Where a text can be read in two ways, it is on another computer.
---
--- Which computer counts as the user's own (that of the project) is up to the caller, and so is
--- whether a text is a path at all: `// a comment` is answered like a path.

local uris = require("lib.nvim.uri")
local decode = uris.decode

---@param text string
---@return string
local function slashes(text)
  return (text:gsub("\\", "/"))
end

---Whether `..` behind the computer leads above its share, to another one
---(`//server/share/../../other`).
---@param rest string
---@return boolean
local function climbs(rest)
  local depth = 0
  for part in rest:gmatch("[^/]+") do
    if part == ".." then
      depth = depth - 1
      if depth < 1 then
        return true
      end
    elseif part ~= "." then
      depth = depth + 1
    end
  end
  return false
end

---The computer in a path with forward slashes only, in lower case.
---@param path string
---@return string|nil
local function host_of(path)
  path = path:gsub("^/%?%?/", "//?/")
  local host, rest
  local device = path:match("^//[?.]/(.*)$")
  if device then
    -- the prefix hides the share from `climbs`: any ".." can lead from a drive to a share
    if ("/" .. device .. "/"):find("/../", 1, true) then
      return ""
    end
    if device:find("^%a:") or device:find("^[Vv]olume{") then
      return nil
    end
    host, rest = device:match("^[Uu][Nn][Cc]/+([^/]+)(.*)$")
    if not host then
      return ""
    end
  else
    host, rest = path:match("^//+([^/]+)(.*)$")
    if not host then
      return nil
    end
  end
  -- "///?/x" and "//../x" have no computer where its name belongs
  if host == "?" or host == "." or host == ".." or climbs(rest) then
    return ""
  end
  return host:lower()
end

---@param path string  a path or a `file:` URI, with either kind of separator
---@return string|nil host  # lower case; `""`: another computer, but which one is not clear; nil: this one
return function(path)
  local uri = uris.as_file(path)
  if not uri then
    return host_of(slashes(path))
  end
  uri = slashes(uri:sub(#"file:" + 1))
  -- split before decoding: an escaped slash is no end of the computer's name
  local authority, rest = uri:match("^//([^/]*)(.*)$")
  local name = slashes(decode(authority or ""))
  local tail = slashes(decode(rest or uri))
  if name == "" then
    return host_of(tail)
  end
  -- "file://C:/x" is the drive, as in `lib.nvim.uri`; "file://c:445/x" is a computer and a port
  if name:find("^%a:$") or name:find("^%a:/") then
    return nil
  end
  return host_of("//" .. name .. tail) or ""
end
