---@module 'lib.nvim.cross.fs.mutate'
--- Injection-safe file mutation primitives, built directly on libuv (no shell
--- involved) — safe to use with untrusted/user-controlled paths.
---
--- Every mutation is routed through `M.retry`, which re-attempts the operation
--- when libuv reports a *transient sharing* error (`EPERM`/`EACCES`/`EBUSY`).
--- On Windows those are routinely returned for a file that is perfectly
--- deletable a few milliseconds later: an open directory watcher, the search
--- indexer, OneDrive or an AV scanner still holds a handle. A single immediate
--- failure is therefore not evidence that the operation is impossible.
--- On POSIX these errors mean what they say, so retrying is off by default
--- there (`M.defaults.attempts` is 1) and this stays a plain passthrough.

local copy = require("lib.nvim.fs.write._copy")
local rename_new = require("lib.nvim.cross.fs.mutate._rename_new")
local respelling = require("lib.nvim.cross.fs.mutate._respelling")
local retry = require("lib.nvim.cross.fs.mutate._retry")

local M = {}

---@internal
---@return uv
local function uv()
  return vim.uv or vim.loop
end

-- ── Retry ─────────────────────────────────────────────────────────────────────

---`copy_file` and `rename_file` know `excl`. An older lib.nvim ignores the option and replaces the target: a plugin
---that must not looks here first.
M.has_excl = true

---@type Lib.Cross.Fs.Mutate.RetryOpts
M.defaults = retry.defaults

---@param opts? Lib.Cross.Fs.Mutate.RetryOpts
---@return Lib.Cross.Fs.Mutate.RetryOpts
local function with_defaults(opts)
  return vim.tbl_extend("force", M.defaults, opts or {})
end

---Run `op` until it succeeds or its error stops looking transient. The wait between two attempts keeps the event
---loop running (see `mutate._retry`).
---@param op fun(): boolean|nil, string|nil  Returns libuv-style ok, err.
---@param opts? Lib.Cross.Fs.Mutate.RetryOpts
---@return boolean ok
---@return string|nil err  Error of the final attempt.
function M.retry(op, opts)
  return retry.run(op, with_defaults(opts))
end

-- ── Primitives ────────────────────────────────────────────────────────────────

---@param path string
---@param opts? Lib.Cross.Fs.Mutate.RetryOpts
---@return boolean ok
---@return string|nil err
function M.delete_file(path, opts)
  return M.retry(function()
    return uv().fs_unlink(path)
  end, opts)
end

---Copy a file. The copy is made beside `dst` and takes its name once it is complete: a copy that fails leaves the old
---file, or nothing where there was none. It has the mode of `src`. A target that is there keeps its owner, its links
---and its hard links (`lib.nvim.fs.write.atomic` has the rules), and a write-protected one is refused. `src` and `dst`
---being one file, also through a link or a hard link, is an error. With `opts.excl` a target that is there is one too
---(`EEXIST`), even if it turns up while the copy is made.
---@param src string
---@param dst string
---@param opts? Lib.Cross.Fs.Mutate.TargetOpts
---@return boolean ok
---@return string|nil err
function M.copy_file(src, dst, opts)
  return copy(src, dst, with_defaults(opts))
end

---Whether `dst` is the name `src` has already, in other upper and lower case, on a file system that ignores case:
---`dst` is there then, but a rename replaces nothing. False in doubt, and for two hard links `Foo` and `foo`.
---@param src string
---@param dst string
---@return boolean
function M.is_respelling(src, dst)
  return respelling(uv(), src, dst)
end

---Rename a file or a folder. A file that has the name `dst` is replaced; with `opts.excl` that is an error (`EEXIST`),
---even if it turns up at the last moment. `Foo` to `foo` is none (`M.is_respelling`).
---@param src string
---@param dst string
---@param opts? Lib.Cross.Fs.Mutate.TargetOpts
---@return boolean ok
---@return string|nil err
function M.rename_file(src, dst, opts)
  return M.retry(function()
    if opts and opts.excl then
      return rename_new(uv(), src, dst)
    end
    return uv().fs_rename(src, dst)
  end, opts)
end

---@internal
---The deepest part of `path` that exists, if it is a directory.
---@param path string
---@return string|nil dir  nil when the deepest existing part is not a directory (a file in the way); `""` when
---  nothing of `path` exists.
local function deepest_existing(path)
  local cur = path
  while true do
    local stat = uv().fs_stat(cur)
    if stat then
      return stat.type == "directory" and cur or nil
    end
    local parent = vim.fn.fnamemodify(cur, ":h")
    if parent == cur or parent == "" or parent == "." then
      return ""
    end
    cur = parent
  end
end

---Create `path` and all missing parent directories (`mkdir -p` semantics),
---without invoking a shell.
---@param path string
---@param opts? Lib.Cross.Fs.Mutate.RetryOpts
---@return boolean ok
---@return string|nil err
function M.mkdir_p(path, opts)
  return M.retry(function()
    -- vim.fn.mkdir raises instead of returning an error, so normalize it to
    -- the libuv-style (ok, err) contract M.retry expects. Note that Vim's
    -- message (`Vim:E739: Cannot create directory: …`) carries no libuv error
    -- code, so is_transient never matches and this in practice does not retry
    -- — it goes through M.retry for a uniform signature, not for the retry.
    local ok, err = pcall(vim.fn.mkdir, path, "p")
    if ok then
      return true, nil
    end
    -- Two processes that make the same folder at once (the temp folder `nvim`, say) race: the one that loses
    -- gets E739 "file already exists" although the folder is there and is what was asked for. The race can also
    -- be lost on a parent (`~/.cache/nvim` made by the other process while this one made the chain below it), and
    -- with many processes it is lost again on a deeper link. Every lost race leaves one more link made, so try
    -- again as long as the chain grew; that ends after at most as many tries as the path has links.
    local reached = nil
    for _ = 1, select(2, path:gsub("[/\\]", "")) + 1 do
      local stat = uv().fs_stat(path)
      if stat and stat.type == "directory" then
        return true, nil
      end
      local now = deepest_existing(path)
      if now == nil or (reached ~= nil and #now <= #reached) then
        -- A file in the way, or no new link since the last try: a real failure, not a race.
        break
      end
      reached = now
      ok, err = pcall(vim.fn.mkdir, path, "p")
      if ok then
        return true, nil
      end
    end
    local stat = uv().fs_stat(path)
    if stat and stat.type == "directory" then
      return true, nil
    end
    return false, tostring(err)
  end, opts)
end

---Remove an empty directory.
---@param path string
---@param opts? Lib.Cross.Fs.Mutate.RetryOpts
---@return boolean ok
---@return string|nil err
function M.rmdir(path, opts)
  return M.retry(function()
    return uv().fs_rmdir(path)
  end, opts)
end

---Create a symbolic link at `link_path` pointing to `target`. `target` is
---stored verbatim (relative or absolute) — resolve it to an absolute path
---before calling this if the link must not depend on `link_path`'s location.
---"Verbatim" is a POSIX guarantee only: Windows canonicalizes the target when
---it writes the reparse point, so `fs_readlink` reads back an all-backslash
---path even for a target passed in with forward slashes. Compare read-back
---targets through `lib.nvim.cross.fs.separators.unify_slashes`.
---@param target string      What the link points to. Need not exist.
---@param link_path string   Where to create the link.
---@param is_dir? boolean    Windows needs to know upfront whether `target` is
---                          a directory (`uv_fs_symlink`'s `dir` flag); ignored
---                          on POSIX, where the same call handles both.
---@param opts? Lib.Cross.Fs.Mutate.RetryOpts
---@return boolean ok
---@return string|nil err
function M.symlink(target, link_path, is_dir, opts)
  return M.retry(function()
    return uv().fs_symlink(target, link_path, is_dir and { dir = true } or nil)
  end, opts)
end

---Create a hard link at `link_path` pointing to the existing file `target`.
---Files only: neither Windows nor POSIX allows an unprivileged hard link to a
---directory — use `M.symlink` for those.
---@param target string      Existing file to link to.
---@param link_path string   Where to create the link.
---@param opts? Lib.Cross.Fs.Mutate.RetryOpts
---@return boolean ok
---@return string|nil err
function M.hardlink(target, link_path, opts)
  return M.retry(function()
    return uv().fs_link(target, link_path)
  end, opts)
end

---@type Lib.Cross.Fs.Mutate
return M
