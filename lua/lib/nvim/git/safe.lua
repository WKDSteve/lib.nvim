---@module 'lib.nvim.git.safe'
---@brief [[
--- lib.nvim.git.safe -- the one list of switches that keep a repository from starting programs.
---
--- The configuration a repository brings itself can name programs for git to run: a textconv, an external diff,
--- `gpg.program` behind `log.showSignature`, `core.fsmonitor`, hooks, `core.sshCommand`, a credential helper. Looking
--- at such a repository must not run them. What a call gets depends on what it is for:
---
---   * `read`:  it only looks (`status`, `log`, `show`, `diff`, `blame`, `ls-files`, ...). Nothing the repository names
---     itself may run; what the user configured (global, system) stays in force.
---   * `act`:   the user asked for a change (`commit`, `push`, `pull`, `checkout`, `add`). The repository's settings are
---     wanted there -- hooks, filters, signing, `core.sshCommand` -- so nothing is switched off.
---   * `fetch`: a fetch in a repository nobody vouched for (`opts.untrusted`). See also `check_fetch`, which refuses
---     what no switch can turn off.
---
--- The filters of the repository (`filter.<name>.clean`/`process`), which `status`, `diff` and `blame` run for a file
--- whose time stamp changed, are off for `opts.untrusted` only. Without them git calls every such file modified, so a
--- repository that uses them (git-crypt, `git lfs install --local`) would be shown wrongly.
---
--- Every switch is a `-c` or an old option: a git that does not know a setting ignores it.
---@brief ]]

local M = {}

local uv = vim.uv or vim.loop

---@alias Lib.Git.Purpose "read"|"act"|"fetch"

-- ── the list ─────────────────────────────────────────────────────────────────

local NO_HOOKS = "core.hooksPath=/dev/null"
--- A transport that IS a command; a repository can allow it for itself.
local NO_EXT = "protocol.ext.allow=never"

--- `-c` settings of every reading call (`post-index-change` is the hook a `diff` can run). `core.fsmonitor` is added
--- by `fsmonitor`.
local READ = { NO_HOOKS, NO_EXT }

--- Verbs that report the configuration: a switch would be their answer. They start nothing.
local REPORTS = { config = true, var = true }

--- `-c` settings of a fetch in an untrusted repository, and the options of the verb. `gc.*` can name a program too.
local FETCH = {
  NO_HOOKS,
  "core.fsmonitor=false",
  "gc.auto=0",
  "maintenance.auto=false",
  NO_EXT,
}
local FETCH_FLAGS = { "--no-recurse-submodules" }

--- No transport at all: a missing object of a partial clone is then not fetched. By name too, because a
--- `protocol.<name>.allow` of the repository beats `protocol.allow`, but not the same name on the command line.
local NO_TRANSPORT = { "protocol.allow=never" }
for _, name in ipairs({ "file", "git", "ssh", "http", "https", "ftp", "ftps", "fd" }) do
  NO_TRANSPORT[#NO_TRANSPORT + 1] = ("protocol.%s.allow=never"):format(name)
end

--- Verbs that only read, whatever their arguments are. Others (`stash`, `branch`, `config`, ...) can do both: they are
--- a reading call when the caller says so (`opts.read_only`).
local READ_VERBS = {}
for _, verb in ipairs({
  "annotate",
  "blame",
  "cat-file",
  "check-attr",
  "check-ignore",
  "cherry",
  "describe",
  "diff",
  "diff-files",
  "diff-index",
  "diff-tree",
  "for-each-ref",
  "grep",
  "log",
  "ls-files",
  "ls-tree",
  "merge-base",
  "name-rev",
  "range-diff",
  "rev-list",
  "rev-parse",
  "shortlog",
  "show",
  "show-ref",
  "status",
  "whatchanged",
}) do
  READ_VERBS[verb] = true
end

--- Which options a verb takes against `diff.external`/`diff.<name>.command` and `diff.<name>.textconv`.
local DIFF_VERBS, TEXTCONV_VERBS = {}, { blame = true, annotate = true }
for _, verb in ipairs({
  "diff",
  "diff-files",
  "diff-index",
  "diff-tree",
  "log",
  "reflog",
  "show",
  "whatchanged",
}) do
  DIFF_VERBS[verb], TEXTCONV_VERBS[verb] = true, true
end

--- Verbs that talk to a remote on purpose.
local NETWORK_VERBS =
  { fetch = true, pull = true, push = true, remote = true, ["ls-remote"] = true }

--- Settings that make a fetch start a program, by the name git lists them under, and by the bare key in a file.
local FETCH_PROGRAMS = {
  { "^core%.sshcommand$", "sshcommand" },
  { "^core%.askpass$", "askpass" },
  { "^core%.gitproxy$", "gitproxy" },
  { "^core%.alternaterefscommand$", "alternaterefscommand" },
  { "^credential%..*helper$", "helper" },
  { "^remote%..*%.uploadpack$", "uploadpack" },
  { "^remote%..*%.vcs$", "vcs" },
  { "^fetch%.bundleuri$", "bundleuri" },
}

-- ── what the repository's own configuration names ────────────────────────────

local MAX_CONFIG = 1024 * 1024 -- of one file, and of all together
local MAX_FILES = 64

---@param path string
---@return uv.fs_stat.result|nil
local function stat(path)
  return (uv.fs_stat(path))
end

--- A small regular file; never a device or a pipe, which an `include` could name.
---@param path string
---@return string|nil text
---@return boolean|nil unsure It exists, but was not read.
local function read(path)
  local st = stat(path)
  if not st then
    return nil
  end
  if st.type ~= "file" or st.size > MAX_CONFIG then
    return nil, true
  end
  local fd = io.open(path, "rb")
  local text = fd and fd:read("*a")
  if fd then
    fd:close()
  end
  return text, text == nil or nil
end

---@param path string
---@return boolean
local function is_absolute(path)
  return path:sub(1, 1) == "/" or path:match("^%a:[/\\]") ~= nil or path:sub(1, 2) == "\\\\"
end

---@class Lib.Git.Safe.Config
---@field text string      The configuration files, lower case, one after the other, each ending with a line break.
---@field raw string       The same in the case it is written in: the name in `[filter "<name>"]` has one.
---@field unsure boolean   Some of it could not be read: take everything as named.
---@field gitdirs string[] The git directories looked at.

--- Add a configuration file and what it includes. The condition of an `includeIf` is not evaluated.
---@param cfg Lib.Git.Safe.Config
---@param path string
---@param seen table<string, boolean|integer>
local function add_file(cfg, path, seen)
  if seen[path] or cfg.unsure then
    return
  end
  seen[path] = true
  seen.n = (seen.n or 0) + 1
  if seen.n > MAX_FILES or #cfg.text > MAX_CONFIG then
    cfg.unsure = true
    return
  end
  local text, unsure = read(path)
  cfg.unsure = cfg.unsure or unsure == true
  if not text then
    return
  end
  local lower = text:lower()
  cfg.text = cfg.text .. "\n" .. lower .. "\n"
  cfg.raw = cfg.raw .. "\n" .. text .. "\n"
  if not lower:find("%[%s*include") then
    return
  end
  local pos = 1
  while not cfg.unsure do
    local _, eq = lower:find("%f[%w%-]path%s*=", pos)
    if not eq then
      return
    end
    local value = vim.trim(text:match("^[^\r\n]*", eq + 1))
    value = value:match('^"([^"]*)"$') or value
    if package.config:sub(1, 1) == "\\" then
      value = value:gsub("\\\\", "/")
    end
    if value:sub(1, 2) == "~/" then
      value = (uv.os_homedir() or "") .. value:sub(2)
    end
    if value:find('["\\#;%c]') or value:sub(1, 1) == "~" or value:sub(1, 2) == "%(" then
      cfg.unsure = true
    elseif value ~= "" then
      add_file(cfg, is_absolute(value) and value or (vim.fs.dirname(path) .. "/" .. value), seen)
    end
    pos = eq + 1
  end
end

---@param cfg Lib.Git.Safe.Config
---@param gitdir string
---@param seen table
local function add_gitdir(cfg, gitdir, seen)
  cfg.gitdirs[#cfg.gitdirs + 1] = gitdir
  add_file(cfg, gitdir .. "/config", seen)
  add_file(cfg, gitdir .. "/config.worktree", seen)
  local common = read(gitdir .. "/commondir")
  common = common and common:gsub("[\r\n]+$", "") or "" -- like git: a blank belongs to the name
  if common ~= "" then
    add_file(cfg, (is_absolute(common) and common or (gitdir .. "/" .. common)) .. "/config", seen)
  end
end

--- The configuration of the repository git would use for `dir`, read from the files: no process, so it can be asked
--- before every call. Every `.git` above `dir` is taken in, not only the nearest: git skips one it finds invalid.
---@param dir string|nil Default: the cwd.
---@param env? table<string, any> The extra environment of the call (`GIT_DIR`).
---@return Lib.Git.Safe.Config
function M.repo_config(dir, env)
  ---@type Lib.Git.Safe.Config
  local cfg = { text = "", raw = "", unsure = false, gitdirs = {} }
  local seen = {}
  local start = uv.fs_realpath(dir and dir ~= "" and dir or ".")
  if not start then
    cfg.unsure = true
    return cfg
  end
  start = start:gsub("\\", "/")
  for _, name in ipairs({ "GIT_DIR", "GIT_COMMON_DIR" }) do
    local value = (env and env[name]) or uv.os_getenv(name)
    if value and value ~= "" then
      add_gitdir(cfg, is_absolute(value) and value or (start .. "/" .. value), seen)
    end
  end
  local level = start
  while true do
    local base = level:gsub("/+$", "")
    local st = stat(base .. "/.git")
    if st and st.type == "directory" then
      add_gitdir(cfg, base .. "/.git", seen)
    elseif st then
      local text, unsure = read(base .. "/.git")
      local target = text and text:match("^gitdir: (.-)[\r\n]*$")
      cfg.unsure = cfg.unsure or unsure == true
      if target and target ~= "" then
        add_gitdir(cfg, is_absolute(target) and target or (base .. "/" .. target), seen)
      end
    end
    if stat(base .. "/HEAD") and stat(base .. "/objects") then
      add_gitdir(cfg, base ~= "" and base or "/", seen) -- a bare repository, or `dir` is inside a `.git`
    end
    local parent = vim.fs.dirname(level)
    if not parent or parent == level then
      return cfg
    end
    level = parent
  end
end

--- Whether the configuration sets `key`. A key cannot be quoted, escaped or continued on the next line, so it stands
--- there literally, right behind a section header too. Without a value (`promisor` alone) it is true. More than git
--- sees may be found (a word in a value), never less.
---@param cfg Lib.Git.Safe.Config
---@param key string Lower case, without the section.
---@return boolean
function M.names(cfg, key)
  return cfg.unsure or cfg.text:find("%f[%w%-]" .. vim.pesc(key) .. "[ \t]*[=\r\n#;]") ~= nil
end
local names = M.names

--- Whether a diff would show a submodule by running `git diff` in there (`diff.submodule=diff`), with the programs the
--- submodule names: no option of the outer call reaches it. The user can have set it, so their files are read, too (the
--- system-wide one is not).
---@param cfg Lib.Git.Safe.Config
---@param env table<string, any>|nil
---@return boolean
local function diffs_submodules(cfg, env)
  if names(cfg, "submodule") then
    return true
  end
  ---@type Lib.Git.Safe.Config
  local user = { text = "", raw = "", unsure = false, gitdirs = {} }
  local seen = {}
  local file = (env and env.GIT_CONFIG_GLOBAL) or uv.os_getenv("GIT_CONFIG_GLOBAL")
  if file then
    add_file(user, file, seen)
  else
    local home = uv.os_homedir() or ""
    add_file(user, home .. "/.gitconfig", seen)
    local xdg = uv.os_getenv("XDG_CONFIG_HOME")
    add_file(user, (xdg and xdg ~= "" and xdg or (home .. "/.config")) .. "/git/config", seen)
  end
  return user.unsure or user.text:find('%f[%w%-]submodule[ \t]*=[ \t]*"?diff') ~= nil
end

--- Whether a missing object would be fetched with a program the repository names.
---@param cfg Lib.Git.Safe.Config
---@return boolean
local function lazy_fetch_starts(cfg)
  if not (cfg.unsure or names(cfg, "promisor") or names(cfg, "partialclone")) then
    return false
  end
  for _, entry in ipairs(FETCH_PROGRAMS) do
    if names(cfg, entry[2]) then
      return true
    end
  end
  return false
end

-- ── the filters of an untrusted repository ───────────────────────────────────

--- Verbs that compare or show the work tree, and so run a filter.
local WORKTREE_VERBS = {
  annotate = true,
  blame = true,
  describe = true,
  diff = true,
  ["diff-files"] = true,
  ["diff-index"] = true,
  ["ls-files"] = true,
  status = true,
}
local MAX_FILTERS = 50

--- The names of the filters the repository sets.
---@param cfg Lib.Git.Safe.Config
---@return string[]
local function filter_names(cfg)
  local list, seen = {}, {}
  local pos = 1
  while #list <= MAX_FILTERS do
    local _, last = cfg.text:find("%[[ \t]*filter", pos)
    if not last then
      break
    end
    pos = last + 1
    local name = cfg.text:match("^%.([%w%-%.]+)%]", pos) -- `[filter.name]`, in lower case for git, too
    local open = cfg.raw:match('^[ \t]*"()', pos)
    if open then
      local out = {}
      while true do
        local char = cfg.raw:sub(open, open)
        if char == "\\" then
          open = open + 1
          char = cfg.raw:sub(open, open)
        elseif char == '"' then
          name = table.concat(out)
          break
        end
        if char == "" or char == "\n" then
          break
        end
        out[#out + 1] = char
        open = open + 1
      end
      pos = open
    end
    if name and not seen[name] then
      seen[name] = true
      list[#list + 1] = name
    end
  end
  return list
end

--- The arguments that switch the filters of the repository off. A name with a `=` cannot be set with `-c`; then, and
--- where not all names are known, git is made to fail (the variable does not exist) instead of running one.
---@param cfg Lib.Git.Safe.Config
---@param verb string|nil
---@return string[]
local function no_filters(cfg, verb)
  local out = {}
  local list = filter_names(cfg)
  local stuck = cfg.unsure and "unknown" or #list > MAX_FILTERS and "too-many" or nil
  for _, name in ipairs(list) do
    if name:find("=", 1, true) then
      stuck = stuck or name
    else
      for _, setting in ipairs({ "clean=", "smudge=", "process=", "required=false" }) do
        out[#out + 1] = "-c"
        out[#out + 1] = ("filter.%s.%s"):format(name, setting)
      end
    end
  end
  if stuck and WORKTREE_VERBS[verb] then
    return { ("--config-env=filter.%s.clean=LIB_NVIM_UNTRUSTED_FILTER"):format(stuck) }
  end
  return out
end

-- ── core.fsmonitor ───────────────────────────────────────────────────────────

--- What git answered per git directory: whether `core.fsmonitor` is `true` there. Only speed hangs on it.
---@type table<string, { on: boolean, at: integer }>
local builtin = {}
local BUILTIN_TTL_NS = 300 * 1e9

--- The value a reading call pins `core.fsmonitor` to: always a boolean, so no path the repository -- or a submodule,
--- which `status` looks into -- names is run. `true` is git's own daemon and keeps a big repository fast; it stays on
--- where it is on. Only a repository that daemon has served has its folder, so elsewhere nothing is asked.
---@param cfg Lib.Git.Safe.Config
---@param verb string|nil
---@param ask? fun(on_done: fun(on: boolean)) Asks git for the setting, in the background; until then it is off.
---@return string
local function fsmonitor(cfg, verb, ask)
  if verb == "status" or verb == "diff" then
    for _, gitdir in ipairs(cfg.gitdirs) do
      if stat(gitdir .. "/fsmonitor--daemon") then
        local known = builtin[gitdir]
        if ask and (not known or uv.hrtime() - known.at > BUILTIN_TTL_NS) then
          known = { on = known ~= nil and known.on, at = uv.hrtime() }
          builtin[gitdir] = known
          ask(function(on)
            builtin[gitdir] = { on = on, at = uv.hrtime() }
          end)
        end
        return "core.fsmonitor=" .. tostring(known ~= nil and known.on)
      end
    end
  end
  return "core.fsmonitor=false"
end

-- ── the arguments of a call ──────────────────────────────────────────────────

--- Options before the verb that take their value as the next argument.
local WITH_VALUE = {
  ["-c"] = true,
  ["-C"] = true,
  ["--git-dir"] = true,
  ["--work-tree"] = true,
  ["--namespace"] = true,
  ["--super-prefix"] = true,
  ["--config-env"] = true,
  ["--attr-source"] = true,
}

--- Where the verb stands in the arguments after `git`, the directory a `-C` in front of it leads to, and whether a
--- `--git-dir` names the repository.
---@param args string[]
---@param dir string|nil
---@return integer|nil index
---@return string|nil dir
---@return boolean elsewhere
local function find_verb(args, dir)
  local i, elsewhere = 1, false
  while args[i] do
    local arg = args[i]
    if type(arg) ~= "string" or arg:sub(1, 1) ~= "-" then
      return i, dir, elsewhere
    end
    elsewhere = elsewhere or arg:match("^%-%-git%-dir") ~= nil
    if arg == "-C" and type(args[i + 1]) == "string" then
      local to = args[i + 1]
      dir = (is_absolute(to) or not dir or dir == "") and to or (dir .. "/" .. to)
    end
    i = i + (WITH_VALUE[arg] and 2 or 1)
  end
  return nil, dir, elsewhere
end

---@class Lib.Git.Safe.Call
---@field dir? string
---@field env? table<string, any>
---@field read_only? boolean The caller only reads, whatever the verb is.
---@field untrusted? boolean See `Lib.Git.Opts`.
---@field ask_fsmonitor? fun(on_done: fun(on: boolean))

--- What a call is for, when its caller did not say: by its verb.
---@param args string[] What comes after `git`.
---@param call? Lib.Git.Safe.Call
---@return Lib.Git.Purpose
function M.purpose(args, call)
  local index = find_verb(args)
  local verb = index and args[index]
  local after = index and args[index + 1]
  if verb == "reflog" and (not after or after == "show" or after:sub(1, 1) == "-") then
    return "read"
  end
  if verb == "fetch" and call and call.untrusted then
    return "fetch"
  end
  if (call and call.read_only) or READ_VERBS[verb] then
    return "read"
  end
  return "act"
end

--- The arguments with the switches of `purpose`: settings in front, options right behind the verb, so that an
--- option the caller passes for itself (`--textconv`) still wins. An `act` is returned as it is.
---@param purpose Lib.Git.Purpose
---@param args string[] What comes after `git`; not changed.
---@param call? Lib.Git.Safe.Call
---@return string[]
function M.args(purpose, args, call)
  if purpose == "act" then
    return args
  end
  call = call or {}
  local index, dir, elsewhere = find_verb(args, call.dir)
  local verb = index and args[index]
  if REPORTS[verb] then
    return args
  end
  local front, settings, flags = {}, {}, {}
  if purpose == "fetch" then
    vim.list_extend(settings, FETCH)
    vim.list_extend(flags, FETCH_FLAGS)
  elseif purpose == "read" then
    local cfg = M.repo_config(dir, call.env)
    cfg.unsure = cfg.unsure or elsewhere
    for _, setting in ipairs(READ) do
      -- `rev-parse --git-path hooks` answers with the setting, and it runs no hook
      if not (setting == NO_HOOKS and verb == "rev-parse") then
        settings[#settings + 1] = setting
      end
    end
    settings[#settings + 1] = fsmonitor(cfg, verb, call.ask_fsmonitor)
    local all = call.untrusted == true
    -- either half can be the user's: a global showSignature runs the gpg.program of the repository
    if all or names(cfg, "showsignature") or cfg.text:find("%[%s*gpg") then
      settings[#settings + 1] = "log.showSignature=false"
    end
    if lazy_fetch_starts(cfg) and not NETWORK_VERBS[verb] then
      vim.list_extend(settings, NO_TRANSPORT)
    end
    if all then
      vim.list_extend(front, no_filters(cfg, verb))
    end
    local after = index and args[index + 1]
    if verb == "reflog" and after and after:sub(1, 1) ~= "-" then
      verb, index = after == "show" and verb or nil, index + 1 -- `reflog show` takes them, `reflog expire` does not
    end
    if all and (verb == "status" or DIFF_VERBS[verb]) then
      flags[#flags + 1] = "--ignore-submodules=dirty" -- a submodule names filters of its own
    end
    if DIFF_VERBS[verb] and diffs_submodules(cfg, call.env) then
      settings[#settings + 1] = "diff.submodule=log" -- the commits of the submodule, listed by the outer git
    end
    if DIFF_VERBS[verb] and (all or names(cfg, "external") or names(cfg, "command")) then
      flags[#flags + 1] = "--no-ext-diff"
    end
    if TEXTCONV_VERBS[verb] and (all or names(cfg, "textconv")) then
      flags[#flags + 1] = "--no-textconv"
    end
  else
    error(("lib.nvim.git.safe: unknown purpose %s"):format(vim.inspect(purpose)), 2)
  end
  local out = {}
  for _, setting in ipairs(settings) do
    out[#out + 1] = "-c"
    out[#out + 1] = setting
  end
  vim.list_extend(out, front)
  for i, arg in ipairs(args) do
    out[#out + 1] = arg
    if i == index then
      vim.list_extend(out, flags)
    end
  end
  return out
end

--- Whether a fetch may run in an untrusted repository: the repository itself (scope `local` or `worktree`, files it
--- includes among them) sets no program for it, and `remote`, when given, exists. Reading the names starts nothing.
--- `--show-scope` needs git 2.26; an answer that cannot be read is a no.
---@param run fun(args: string[], on_done: fun(res: Lib.Git.RunResult)) Runs git in the repository, only reading.
---@param remote string|nil
---@param on_done fun(refused: string|nil)
---@return any handle What `run` returned.
function M.check_fetch(run, remote, on_done)
  return run({ "config", "--list", "--show-scope", "--name-only", "-z" }, function(res)
    if not res.ok then
      return on_done("the configuration of the repository could not be read")
    end
    local has_remote = remote == nil
    for scope, key in res.stdout:gmatch("(%Z*)%z(%Z*)%z") do
      has_remote = has_remote or key == "remote." .. remote .. ".url"
      if scope == "local" or scope == "worktree" then
        for _, entry in ipairs(FETCH_PROGRAMS) do
          if key:lower():match(entry[1]) then
            return on_done(
              ("not fetched: the configuration of the repository sets %s, which starts a program"):format(
                key
              )
            )
          end
        end
      end
    end
    -- without the remote git would read its name as a path
    on_done(not has_remote and ("the repository has no remote %s"):format(remote) or nil)
  end)
end

return M
