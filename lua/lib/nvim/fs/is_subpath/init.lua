---@module 'lib.nvim.fs.is_subpath'

-- `vim.fs.normalize` always returns forward-slash paths on every OS, so the
-- separator appended to `base` below must be "/" too — not the native
-- `package.config:sub(1,1)`, which would never match the normalized prefix on
-- Windows.
local literal = require("lib.nvim.fs.literal")
local normkey = require("lib.nvim.fs.normkey")

-- Lowercase for `ignore_case`. `string.lower` only folds ASCII, which would leave
-- `Ärger` and `ärger` -- one folder on NTFS/APFS -- apart, so anything with a high
-- byte goes through `vim.fn.tolower` (callable from a fast event, never throws on
-- invalid UTF-8); the all-ASCII common case stays in Lua. Same helper as
-- `lib.nvim.fs.roots`. The result may differ in length from `s` (`İ` -> `i`), which
-- is harmless here: only the two folded strings are compared with each other.
---@param s string
---@return string
local function lower(s)
  if not s:find("[\128-\255]") then
    return s:lower()
  end
  return vim.fn.tolower(s)
end

-- Strip trailing separators so `/v/` and `/v` are one spelling, as the no-`opts`
-- branch already gets from `vim.fs.normalize`. A bare root keeps its slash: `/`
-- stays `/`, and `C:/` stays `C:/` ("C:" alone means "the cwd on drive C").
---@param p string
---@return string
local function trim(p)
  if #p > 1 and not p:match("^%a:/$") then
    return (p:gsub("(.)/+$", "%1"))
  end
  return p
end

-- Without `opts` this stays a pure `vim.fs.normalize` string compare: no
-- syscalls, safe in a `BufReadPost`/`BufWritePost` hot path. Both sides are real
-- names: `$NAME` in them is no variable (with `opts` it never was). What that cannot do is see
-- past two different spellings of the same directory: `vim.fs.normalize` is a
-- string operation, so a Windows 8.3 short name (`C:/Users/STEFAN~1/...`, which
-- is what `vim.fn.tempname()` hands back) or a symlinked prefix (`/var` ->
-- `/private/var` on macOS) compares unequal against its long/real form and the
-- answer is a silent false. Callers comparing against a path from a foreign
-- source -- `tempname()`, an LSP root, a `getcwd()` inherited from another
-- process -- pass `opts` to route both sides through `lib.nvim.fs.normkey`,
-- which resolves that via `uv.fs_realpath`.
---@param path string
---@param base string
---@param opts? Lib.Fs.IsSubpathOpts # absent: normalize only. Present: canonicalize both sides via `normkey` (`realpath` defaults to true there too).
---@return boolean
return function(path, base, opts)
  if opts then
    local o = { realpath = opts.realpath ~= false }
    path, base = trim(normkey(path, o)), trim(normkey(base, o))
  else
    path = literal.normalize(literal.home(path))
    base = literal.normalize(literal.home(base))
  end
  if opts and opts.ignore_case then
    path, base = lower(path), lower(base)
  end
  if path == base then
    return true
  end
  if #path <= #base then
    return false
  end
  if base:sub(-1) ~= "/" then
    base = base .. "/"
  end
  return path:sub(1, #base) == base
end
