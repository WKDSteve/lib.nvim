---@module 'lib.nvim.uri'
--- URI encoding, decoding and file-name conversion on every Neovim version.
---
--- Neovim 0.13 renamed `vim.uri_*()` to `vim.uri.*()` and deprecated the old names. Each function
--- here takes the new one where it exists and the old one otherwise. The check is for the function
--- itself, not for a version, and is made on every call.
---
--- The old file-name functions behave differently for some inputs. `from_fname` and `to_fname` even
--- that out, so both branches answer alike for drive letters, UNC paths, relative paths and URLs.

local M = {}

--- A function of the `vim.uri` namespace (Neovim 0.13+), or nil where it does not exist.
---@param name string
---@return function?
local function modern(name)
  local ns = vim.uri
  if type(ns) == "table" and type(ns[name]) == "function" then
    return ns[name]
  end
  return nil
end

--- Percent-encode `str`. `rfc` selects the characters that stay as they are; the default
--- "rfc3986" keeps those valid in a path, such as `/` and `:`.
---@param str string
---@param rfc? "rfc2396"|"rfc2732"|"rfc3986"
---@return string
function M.encode(str, rfc)
  local fn = modern("encode") or vim.uri_encode
  return fn(str, rfc)
end

--- Decode every `%XX` escape in `str`.
---@param str string
---@return string
function M.decode(str)
  local fn = modern("decode") or vim.uri_decode
  return fn(str)
end

--- `from_fname` on top of `vim.uri_from_fname`, which knows neither UNC paths nor relative paths
--- nor URLs.
---@param path string
---@return string
local function from_fname_old(path)
  -- "scheme:/..." is already a URL. A single letter before the colon is a drive.
  if path:find("^%a[%w+.-]*%w:/") then
    return path
  end
  local windows = package.config:sub(1, 1) == "\\"
  if windows or path:find("^%a:") then
    path = (path:gsub("\\", "/"))
  end
  if path ~= "" and not path:find("^/") and not path:find("^%a:") then
    local cwd = (vim.uv or vim.loop).cwd()
    path = vim.fs.normalize(cwd .. "/" .. path, { expand_env = false })
  end
  local host, rest = path:match("^//([^/]+)(.*)$")
  if host then
    host = host:lower():gsub("[^%w%-%._~!$&'()*+,;=]", function(c)
      return ("%%%02X"):format(c:byte())
    end)
    return "file://" .. host .. vim.uri_encode(rest)
  end
  return vim.uri_from_fname(path)
end

--- The `file://` URI of a path. A relative path is resolved against the current directory, a
--- string that already is a URL ("scheme:/...") comes back unchanged.
---@param path string
---@return string uri
function M.from_fname(path)
  local fn = modern("from_fname")
  if fn then
    return fn(path)
  end
  return from_fname_old(path)
end

--- `to_fname` on top of `vim.uri_to_fname`, which drops one slash of a UNC path, keeps the query
--- and returns backslashes for a drive letter.
---@param uri string
---@return string
local function to_fname_old(uri)
  local scheme, rest = uri:match("^(%a[%w+.-]*):(.*)$")
  if not scheme or #scheme == 1 or scheme:lower() ~= "file" then
    if not scheme then
      error(("Invalid URI: %s"):format(uri))
    end
    return uri -- another scheme, or a drive letter: nothing to convert
  end
  rest = rest:gsub("[?#].*$", "")
  local host, path = rest:match("^//([^/]*)(.*)$")
  if not host then
    path = rest
  elseif vim.uri_decode(host):find("^%a:") then
    path = host .. path -- "file://C:/a": a drive letter, not a host
  elseif host ~= "" and host:lower() ~= "localhost" then
    return "//" .. vim.uri_decode(host):lower() .. vim.uri_decode(path)
  end
  local fname = vim.uri_to_fname("file:///" .. path:gsub("^/+", ""))
  if fname:find("^%a:") then
    fname = fname:gsub("\\", "/")
  end
  return fname
end

--- The file name of a `file:` URI, with forward slashes. Query and fragment are dropped, a URI of
--- another scheme comes back unchanged, a string without a scheme raises.
---@param uri string
---@return string fname
function M.to_fname(uri)
  local fn = modern("to_fname")
  if fn then
    return fn(uri)
  end
  return to_fname_old(uri)
end

--- The `file:` URI in a text, as the handler of a system reads it: blanks and control characters in front are dropped,
--- and so is every `url:`, which Windows takes off. The scheme comes back in lower case, the rest as it is. nil for any
--- other text.
---@param text string
---@return string|nil uri
function M.as_file(text)
  local rest = text:match("^[%s%c]*(.*)$")
  while rest:find("^[Uu][Rr][Ll]:") do
    rest = rest:sub(5)
  end
  rest = rest:match("^[Ff][Ii][Ll][Ee]:(.*)$")
  return rest and "file:" .. rest or nil
end

--- The URI of a buffer's name.
---@param buf integer
---@return string uri
function M.from_buf(buf)
  local fn = modern("from_buf")
  if fn then
    return fn(buf)
  end
  return from_fname_old(vim.api.nvim_buf_get_name(buf))
end

--- The buffer of a URI, added unloaded if there is none yet.
---@param uri string
---@return integer buf
function M.to_buf(uri)
  local fn = modern("to_buf")
  if fn then
    return fn(uri)
  end
  return vim.fn.bufadd(to_fname_old(uri))
end

---@type Lib.Uri
return M
