---@module 'lib.nvim.anonymize.locations'
--- Network and machine names: profile paths, UNC and URL hosts, IP and MAC addresses.

local M = {}

---Tell `sink` what was replaced: a function gets the two words, a list gets a `{ placeholder, value }` entry.
---@param sink Lib.Anonymize.Sink|nil
---@param placeholder string
---@param value string|nil
local function record(sink, placeholder, value)
  if not sink or not value or value == "" then
    return
  end
  if type(sink) == "function" then
    sink(placeholder, value)
  else
    sink[#sink + 1] = { placeholder = placeholder, value = value }
  end
end

---Hosts of public documentation and package sites that identify nobody: kept in a URL. A caller adds its own with
---`opts.keep_hosts`.
---@type string[]
M.KEEP_HOSTS = {
  "microsoft.com",
  "www.microsoft.com",
  "learn.microsoft.com",
  "docs.microsoft.com",
  "support.microsoft.com",
  "download.microsoft.com",
  "dotnet.microsoft.com",
  "devblogs.microsoft.com",
  "go.microsoft.com",
  "aka.ms",
  -- The namespaces of every SOAP, WCF and event-log XML.
  "schemas.microsoft.com",
  "schemas.xmlsoap.org",
  "www.w3.org",
  "github.com",
  "nuget.org",
  "www.nuget.org",
  "api.nuget.org",
}

-- What `M.redact` keeps, set for the run it is doing.
local keep_hosts, keep_bare_suffixes = M.KEEP_HOSTS, {}

--- Profile folders that are not a person.
local SHARED_PROFILES = {
  all = true,
  public = true,
  default = true,
  ["all users"] = true,
  ["default user"] = true,
}

--- A profile folder with spaces in it ("John Smith") is read up to this many
--- bytes: longer is prose that happens to follow a path.
local MAX_SPACED_ACCOUNT = 40

--- The bytes of one word of an account folder: no separator, quote, whitespace,
--- byte Windows forbids in a name, comma or semicolon (those end a name in prose)
--- and no closing parenthesis (`(C:\Users\bob)`).
local ACCOUNT_WORD = "[^\\/%s\"'<>|:*?,;)]+"

--- What may stand in front of a path, a UNC host or a drive-less profile folder:
--- a blank, a quote, `=`, an opening bracket or tag, a comma, a semicolon. A colon
--- is none.
local PATH_LEAD = "[%s\"'=%(,;%[<>]"

---@type table<integer, boolean>
local LEAD_BYTE = {}
--- The bytes that end a path read backwards: a line end, a double quote, a tag, a
--- pipe, a wildcard -- none of them is allowed in a folder name -- and the
--- backslash, which ends one segment. A blank does not, and nor does an apostrophe,
--- a comma, a semicolon or an equals sign: a folder may hold them (`Program Files`,
--- `Maria's Backup`, `Mueller, Hans`).
---@type table<integer, boolean>
local PATH_STOP = {}
--- The same for a path that is read with slashes: the slash ends a segment too.
---@type table<integer, boolean>
local SLASH_PATH_STOP = {}
for b = 0, 255 do
  LEAD_BYTE[b] = string.char(b):find("^" .. PATH_LEAD .. "$") ~= nil
  PATH_STOP[b] = string.char(b):find('^[\\\r\n\t"<>|*]$') ~= nil
  SLASH_PATH_STOP[b] = string.char(b):find('^[\\/\r\n\t"<>|*]$') ~= nil
end

--- The bytes that separate the segments of a path read backwards: the backslash, or
--- both kinds of slash when the folder word has a slash in front of it.
---@type table<integer, true>
local BACKSLASH = { [92] = true }
---@type table<integer, true>
local ANY_SLASH = { [92] = true, [47] = true }

--- How far back a backslash path is read to find what it hangs from: Windows allows
--- 260 bytes in a path, and JSON doubles each of its backslashes. A path that is
--- longer is masked.
local PATH_REACH = 300

--- The folders directly below a drive root that hold the installed programs and the
--- system and never a person's files: `home` and `Users` further down are segments
--- of a program path (`C:\Program Files\Vendor\App\home\bin`,
--- `C:\ProgramData\Vendor\Users\config.xml`), and their short names. Lower case.
---@type table<string, true>
local PROGRAM_ROOTS = {
  ["program files"] = true,
  ["program files (x86)"] = true,
  ["program files (arm)"] = true,
  programdata = true,
  windows = true,
  ["progra~1"] = true,
  ["progra~2"] = true,
  ["progra~3"] = true,
}

--- What no folder name below a program root holds and prose does: a colon (Windows
--- forbids it), a comma, a semicolon. A path that is read back through one of them
--- (`C:\Program Files\x.dll failed, see logs/home/bob`) is prose that merely
--- follows the program path, and shelters nothing.
local PROSE_BYTES = "[,;:]"

--- The folder words that hold the accounts of a machine, lower case: a path that
--- repeats one (`C:\Users\Users\bob`, `\home\Users\bob`) has its account behind the
--- last of them.
---@type table<string, true>
local FOLDER_WORDS = { home = true, users = true }

--- The root of an NT device path (`\Device\HarddiskVolume3\`,
--- `\Device\HarddiskVolumeShadowCopy1\`) and the folder behind it, as the volume
--- of a drive letter: what hangs from it is read like a drive path.
local NT_ROOT = "^\\+[Dd][Ee][Vv][Ii][Cc][Ee]\\+[Hh][Aa][Rr][Dd][Dd][Ii][Ss][Kk]%w*\\+"
  .. '([^\\/\r\n\t"<>|*]+)'

--- What may follow a profile folder of several words: a separator, a quote, a
--- parenthesis, a tag, the end of the line -- and a comma or semicolon, but then
--- only after capitalised words (see `redact_locations`).
local ACCOUNT_END = "[\\/\"')<>\r\n,;]"

--- Words in front of a dotted quad that make it a version ("Version 16.2.0.123").
local VERSION_WORD = { version = true, build = true, release = true, patch = true, hotfix = true }

--- Words that end in "version" and are none ("conversion 10.1.2.3").
local NOT_VERSION_WORD = {
  conversion = true,
  subversion = true,
  reversion = true,
  inversion = true,
  perversion = true,
  diversion = true,
  aversion = true,
  extroversion = true,
  introversion = true,
  transversion = true,
  obversion = true,
}

--- What may stand between such a word and the number.
local BEFORE_SEP = "[%s:=#%-%(%[]"

--- Whether `name` already is one of our placeholders (`[User]`, `[Person 1]`) or
--- the start of one cut at its space. A name that only STARTS with one
--- (`[Contact].beispiel`) is not: what follows it is still to be masked.
---@param name string
---@return boolean
local function is_placeholder(name)
  return name:find("^%[%a[%w %-]*%]?$") ~= nil
end

--- Whether `name` is placeholders and punctuation only (`"[E-Mail]" <[E-Mail]>`, the
--- sender of a mail filed anonymized): a value already masked, no person.
---@param name string
---@return boolean
function M.is_placeholders_only(name)
  local rest, n = name:gsub("%[%u[%w %-]*%]", "")
  return n > 0 and rest:find("[%a\128-\255]") == nil
end

--- The letters that stand directly in front of the number (`Version 16.2.0.1`,
--- `build #25.1.0.2`, `release v16.2.0.10`): only separators and a `v` of its own
--- may sit between (not the end of a word: "dev 10.1.2.3"), and "number" is looked
--- through (`build number 16.2.0.123`, `BuildNumber=16.2.0.123`). A word merely
--- somewhere earlier ("the release server 172.16.5.4") is not them.
---@param before string  the text just before the quad
---@return string|nil run  nil when something other than letters stands there
local function run_before(before)
  local head = before:gsub(BEFORE_SEP .. "+$", "")
  if head:find("%f[%w][vV]$") then
    head = head:sub(1, -2):gsub(BEFORE_SEP .. "*$", "")
  end
  local run = head:match("%a+$")
  if run and run:lower():find("number$") then
    head = head:sub(1, #head - 6):gsub(BEFORE_SEP .. "*$", "")
    run = head:match("%a+$")
  end
  return run
end

--- Whether a run of letters is one of `words` (lower case), as the whole run
--- (`Build`, `BUILD`) or as its last camelCase part (`ClientBuild`). A word that
--- ends another one ("rebuild", "dispatch") is none.
---@param run string
---@param words table<string, true>
---@return boolean
local function is_one_of(run, words)
  return words[run:lower()] == true or words[(run:match("%u%l+$") or ""):lower()] == true
end

--- Whether a run of letters names a version: the word itself (`Build`), its last
--- camelCase part (`ClientBuild`), or a name that ends in "version"
--- (`ServerVersion`, `appversion`) -- not a word that merely ends that way
--- ("conversion").
---@param run string
---@return boolean
local function names_a_version(run)
  if is_one_of(run, VERSION_WORD) then
    return true
  end
  return run:lower():sub(-7) == "version" and not is_one_of(run, NOT_VERSION_WORD)
end

--- Whether a dotted quad is a version or build number rather than an address: a quad directly after
--- "version"/"build" (or a name ending in them: `ServerVersion=`, `appversion:`) or a `v` that touches it
--- (`v16.2.0.1`) is kept; a `v` of its own is the verbose flag (`ssh -v 85.12.34.57`). Nothing else keeps one:
--- a connection line says "Server 85.12.34.57", and a version that is not marked as one is masked with it.
---@param before string  the text just before the quad
---@return boolean
local function is_version_like(before)
  if before:find("%f[%w][vV]$") then
    return true
  end
  local run = run_before(before)
  return run ~= nil and names_a_version(run)
end

--- Whether `host`, as a URL holds it (a port may follow), is one of the kept hosts.
---@param host string
---@return boolean
local function is_kept_host(host)
  local bare = host:gsub(":%d+$", ""):lower()
  -- "https://.my.example.com": the tenant of a documentation example was swallowed as an HTML tag
  -- ("<your tenant name>"); what is left names nobody.
  for _, suffix in ipairs(keep_bare_suffixes) do
    if bare:sub(1, 1) == "." and bare:sub(-#suffix - 1) == "." .. suffix then
      return true
    end
  end
  for _, keep in ipairs(keep_hosts) do
    if bare == keep then
      return true
    end
  end
  return false
end

--- Bytes a URL scheme is made of.
---@type table<integer, boolean>
local SCHEME_BYTE = {}
for b = 0, 255 do
  SCHEME_BYTE[b] = string.char(b):find("^[%w+.%-]$") ~= nil
end

--- `gsub` over the `scheme://host` of every URL in `text`, any scheme (`https`,
--- `net.tcp`, `ldap`, `jdbc:sqlserver`, ...), two characters at least so a drive
--- letter is none. Looks for the `://` first instead of matching a scheme
--- pattern at every letter: a long run of letters and digits (a hash, a base64
--- blob) would be rescanned from each of its bytes.
---@param text string
---@param hit fun(scheme: string, host: string): string|nil  the replacement of `scheme://host`, nil to leave it
---@return string
local function gsub_urls(text, hit)
  local parts, copied, pos = {}, 1, 1
  while true do
    local colon = text:find("://", pos, true)
    if not colon then
      break
    end
    local from = colon
    while from > pos and colon - from < 32 and SCHEME_BYTE[text:byte(from - 1)] do
      from = from - 1
    end
    while from < colon and not text:find("^%a", from) do
      from = from + 1
    end
    local host_from = colon + 3
    local host_to = (text:find("[/%s\"'<>%?#]", host_from) or #text + 1) - 1
    pos = host_to + 1
    if colon - from >= 2 and host_to >= host_from then
      local replaced = hit(text:sub(from, colon + 2), text:sub(host_from, host_to))
      if replaced then
        parts[#parts + 1] = text:sub(copied, from - 1)
        parts[#parts + 1] = replaced
        copied = host_to + 1
      end
    end
  end
  if copied == 1 then
    return text
  end
  parts[#parts + 1] = text:sub(copied)
  return table.concat(parts)
end

--- MAC addresses, replaced by `[MAC]`: six hex pairs and the pairs that go on after
--- them (an EUI-64 is eight, a certificate fingerprint twenty or more), so no tail
--- of the address stays readable. A clock time has three pairs (`12:34:56`), a date
--- none, so nothing like them is taken. Not one `gsub`: it cannot take what follows
--- its match.
---@param text string
---@param sink? Lib.Anonymize.Sink  `record`
---@return string redacted
---@return integer count
local function redact_macs(text, sink)
  local parts, count, copied, pos = {}, 0, 1, 1
  while true do
    local s, e = text:find("%f[%x]%x%x[:%-]%x%x[:%-]%x%x[:%-]%x%x[:%-]%x%x[:%-]%x%x%f[%X]", pos)
    if not s then
      break
    end
    while true do
      local _, more = text:find("^[:%-]%x%x%f[%X]", e + 1)
      if not more then
        break
      end
      e = more
    end
    parts[#parts + 1] = text:sub(copied, s - 1)
    parts[#parts + 1] = "[MAC]"
    record(sink, "[MAC]", text:sub(s, e))
    count = count + 1
    copied, pos = e + 1, e + 1
  end
  if count == 0 then
    return text, 0
  end
  parts[#parts + 1] = text:sub(copied)
  return table.concat(parts), count
end

---@class Lib.Anonymize.Locations
---@field user_paths integer  `C:\Users\<name>\`, `/home/<name>/`
---@field unc integer  `\\host\share`
---@field hosts integer  host names in URLs
---@field ipv4 integer
---@field ipv6 integer
---@field mac integer

--- The strings that name a network and its machines rather than a person: the account in a profile path, the
--- host of a UNC share, the host of a URL (except the kept hosts and loopback), IPv4 addresses (except
--- versions, loopback and `0.0.0.0`), IPv6 addresses and MAC addresses.
---@param text string
---@param sink? Lib.Anonymize.Sink  with it, what each pass replaced is recorded
---@param opts? { keep_hosts?: string[], keep_bare_suffixes?: string[] }
---@return string redacted
---@return Lib.Anonymize.Locations counts
function M.redact(text, sink, opts)
  opts = opts or {}
  keep_hosts, keep_bare_suffixes = opts.keep_hosts or M.KEEP_HOSTS, opts.keep_bare_suffixes or {}
  local counts = { user_paths = 0, unc = 0, hosts = 0, ipv4 = 0, ipv6 = 0, mac = 0 }
  -- Sentinel newlines let a pattern see the very start and the very end of the
  -- text as the edge of a line.
  text = "\n" .. text .. "\n"

  --- Whether the byte `pos` of `text` sits in the path of a URL on a host the text is
  --- about (the kept hosts): `/users/` and `/home/` there are folders of a web
  --- site. On any other host they are an account (`https://intranet.example.de/home/jdoe`
  --- names a person there), and a `file://` URL has no host at all: its
  --- path is a profile path.
  ---@param pos integer
  ---@return boolean
  local function inside_kept_url(pos)
    local before = text:sub(math.max(1, pos - 256), pos - 1)
    if not before:find("://", 1, true) then
      return false
    end
    local start = before:find("%a[%w+.-]*://[^%s\"'<>]*$")
    if not start then
      return false
    end
    local scheme, host = before:match("^(%a[%w+.-]*)://([^/%s\"'<>%?#]*)", start)
    return scheme ~= nil
      and scheme:lower() ~= "file"
      and is_kept_host((host:gsub("[%.,;:!%)]+$", "")))
  end

  --- The folder `text` holds from byte `from` to byte `to`, in lower case; nil without `from`.
  ---@param from integer|nil
  ---@param to integer|nil
  ---@return string|nil
  local function folder(from, to)
    return from and text:sub(from, to):lower() or nil
  end

  --- Whether the folder `root` (lower case; it ends at byte `to`) is one of the
  --- programs and the system, and the path from there to the folder word at `pos` is a
  --- path and no prose.
  ---@param root string|nil
  ---@param to integer|nil
  ---@param pos integer
  ---@return boolean
  local function program_path(root, to, pos)
    return PROGRAM_ROOTS[root] == true and not text:sub(to + 1, pos - 1):find(PROSE_BYTES)
  end

  --- Whether the byte in front of a path (nil: none) is one that starts it: a blank, a
  --- quote, `=`, a bracket, or the colon of a drive whose letter an earlier pass took.
  ---@param byte integer|nil
  ---@return boolean
  local function starts_path(byte)
    return not byte or LEAD_BYTE[byte] or byte == 58
  end

  --- Whether the folder word whose separator stands at `pos` (`/home/`, `\Users\`)
  --- starts a profile path of its own. The path is read back to where it starts: with
  --- both kinds of slash when the folder word has a slash in front of it, with
  --- backslashes alone when it has a backslash. A drive (`D:\Backup\Users\bob`,
  --- `C:\Windows.old\Users\bob`, `C:\cygwin64\home\bob`, `D:/Backup/Users/bob`), a UNC
  --- share (`\\fs01\data\projects\Users\hans`, `\\?\UNC\fs01\Users\hans`,
  --- `\\wsl$\Ubuntu\home\ann`; `\\\\fs01\\Users\\hans` as JSON writes it) or an NT
  --- volume (`\Device\HarddiskVolume3\Users\bob`) holds accounts at any depth -- except
  --- below the folders of the programs and the system (`PROGRAM_ROOTS`:
  --- `C:\Program Files\App\home\bin`, `C:/ProgramData/x/Users/config.xml`, and the
  --- `C$` share of a host that shows the same) -- and only when the path below that
  --- folder holds no prose (`PROSE_BYTES`). A path without such a root does where
  --- it starts at the folder word (`HOMEPATH=\Users\jdoe`, the root of a drive whose
  --- letter an earlier pass took: `D:\home\bob`; `\home\Users\bob`, which holds
  --- nothing but folder words in front) and always with a slash (`/opt/x/home/bob`:
  --- a POSIX path has no drive); a backslash path that merely goes on
  --- (`\Share\Users\y`) is an ordinary segment. A path that is longer than
  --- `PATH_REACH` is masked.
  ---@param pos integer
  ---@return boolean
  local function own_path(pos)
    local slash = text:byte(pos) == 47
    -- A path with a slash in front of its folder word is read with both separators; one
    -- with a backslash as it always was, a slash among its segments is none
    -- (`https://example.de/go?to=/home/sue \Share\Users\y`).
    local sep, stop = BACKSLASH, PATH_STOP
    if slash then
      sep, stop = ANY_SLASH, SLASH_PATH_STOP
    end
    -- The separator bytes that make up this separator (two backslashes in JSON text).
    local i = pos - 1
    while i >= 1 and sep[text:byte(i)] do
      i = i - 1
    end
    local width = pos - i
    if starts_path(text:byte(i)) then
      return true
    end
    local floor = i - PATH_REACH
    -- The first and last byte of the two folders found below the root so far, the one
    -- next to the root last: cut out of `text` only once a root is found.
    local near_from, near_to, far_from, far_to
    -- Whether every folder read so far is a folder word.
    local only_folder_words = true
    while true do
      -- The segment that ends at `i`: back to a separator or a byte that ends a path.
      local last = i
      while i > floor and not stop[text:byte(i)] do
        i = i - 1
      end
      if i <= floor then
        return true
      end
      if only_folder_words and last > i then
        local size = last - i
        only_folder_words = (size == 4 or size == 5)
          and FOLDER_WORDS[text:sub(i + 1, last):lower()] == true
      end
      -- A drive letter ends the segment it stands in (`D:`, `copy D:`).
      if text:byte(last) == 58 and text:sub(i + 1, last):find("%f[%a]%a:$") then
        return not program_path(folder(near_from, near_to), near_to, pos)
      end
      -- A colon that is no drive ends what stands in front of it (`sftp://host/home/x`).
      if slash and text:byte(last) == 58 then
        return true
      end
      if not sep[text:byte(i)] then
        return slash or only_folder_words
      end
      -- The separators in front of the segment: a doubled one marks a UNC host.
      local j = i
      while sep[text:byte(j)] do
        j = j - 1
      end
      if i - j >= 2 * width and text:sub(i + 1, last):find("^[%w%._%-%$%?]+$") then
        local drive_share = near_from and (folder(near_from, near_to) or ""):find("^%a%$$")
        return not (drive_share and program_path(folder(far_from, far_to), far_to, pos))
      end
      -- The path starts at this separator when the byte in front of it ends a token
      -- (`config.xml, /opt/x/home/bob`: a blank stands inside a folder name, never in
      -- front of a separator) or when it holds nothing but folder words so far.
      local before = text:byte(j)
      if (slash and LEAD_BYTE[before]) or (only_folder_words and starts_path(before)) then
        return true
      end
      far_from, far_to, near_from, near_to = near_from, near_to, i + 1, last
      -- The segment just read may be the `Device` of an NT volume root
      -- (`\Device\HarddiskVolume3\`): it is the root wherever the read would go on from
      -- here, whatever stands in front of it (`C:\Windows\x.exe opened \Device\...`,
      -- `NT AUTHORITY\SYSTEM wrote \Device\...`).
      if last - i == 6 then
        local _, volume_end, volume = text:find(NT_ROOT, j + 1)
        if volume then
          return not program_path(volume:lower(), volume_end, pos)
        end
      end
      i = j
    end
  end

  --- Cut what a bracket closes off a name that opened none of it
  --- (`[path=C:\Users\bob][host=x]`): that is the log format's, not the
  --- folder's. A placeholder the name starts with (`[Contact].beispiel`) is
  --- part of it.
  ---@param name string
  ---@return string name
  ---@return string closers  the cut-off rest
  local function split_closers(name)
    local from = #(name:match("^%[%a+%]") or "") + 1
    local close = name:find("[%]}]", from)
    if close and not name:sub(from, close - 1):find("[%[{]") then
      return name:sub(1, close - 1), name:sub(close)
    end
    return name, ""
  end

  --- Whether `name` is an account worth masking: not a shared folder, not a
  --- placeholder an earlier pass left.
  ---@param name string
  ---@return boolean
  local function is_account(name)
    return name ~= "" and not SHARED_PROFILES[name:lower()] and not is_placeholder(name)
  end

  --- The account name after `prefix_pat`. It may hold spaces ("John Smith": a
  --- local account is often named after its person), up to three words and only
  --- when something that ends a path follows -- "C:\Users\bob logged in from
  --- \\srv\x" masks `bob`, not the prose. A comma or semicolon ends such a name
  --- only after capitalised words ("Profile C:\Users\John Smith, loaded", but not
  --- "C:\Users\jdoe failed, retrying").
  ---@param prefix_pat string  a Lua pattern for what stands in front of the name
  ---@param bare_prefix boolean  the prefix is a bare folder word (`/home/`) that may also be a segment of a URL or of an unrelated path
  local function mask_profiles(prefix_pat, bare_prefix)
    for words = 3, 2, -1 do
      local word_run = ACCOUNT_WORD .. (" " .. ACCOUNT_WORD):rep(words - 1)
      text = text:gsub(
        "()(" .. prefix_pat .. ")(" .. word_run .. ")(" .. ACCOUNT_END .. ")",
        function(pos, prefix, name, ending)
          local account, closers = split_closers(name)
          if #account > MAX_SPACED_ACCOUNT or not is_account(account) then
            return nil
          end
          if ending:find("^[,;\r\n]$") and account:find("%f[%w]%l") then
            return nil
          end
          if bare_prefix and (inside_kept_url(pos) or not own_path(pos)) then
            return nil
          end
          counts.user_paths = counts.user_paths + 1
          record(sink, "[User]", account)
          return prefix .. "[User]" .. closers .. ending
        end
      )
    end
    -- Not one `gsub`: a folder word that a path repeats (`C:\Users\Users\bob`) is no
    -- account, and its separator is the start of the match that holds the account.
    local pattern = "()(" .. prefix_pat .. ")(" .. ACCOUNT_WORD .. ")"
    local parts, copied, from = {}, 1, 1
    while true do
      local s, e, pos, prefix, name = text:find(pattern, from)
      if not s then
        break
      end
      from = e + 1
      local account, closers = split_closers(name)
      if
        closers == ""
        and #account <= 5
        and FOLDER_WORDS[account:lower()]
        and text:find("^[\\/]+" .. ACCOUNT_WORD, from)
      then
        from = s + 1
      elseif
        is_account(account)
        and not (bare_prefix and (inside_kept_url(pos) or not own_path(pos)))
      then
        counts.user_paths = counts.user_paths + 1
        record(sink, "[User]", account)
        parts[#parts + 1] = text:sub(copied, s - 1)
        parts[#parts + 1] = prefix .. "[User]" .. closers
        copied = e + 1
      end
    end
    if copied > 1 then
      parts[#parts + 1] = text:sub(copied)
      text = table.concat(parts)
    end
  end
  -- A pass costs a scan of the whole text, so one whose folder name does not
  -- occur in it (checked once, on a lower-case copy) is not run at all.
  local lower = text:lower()
  if lower:find("users", 1, true) then
    mask_profiles("%a:[\\/]+[Uu][Ss][Ee][Rr][Ss][\\/]+", false)
  end
  -- Any path: `/home/<name>/`, `/mnt/c/Users/<name>/`, `\\fs01\Users\<name>`, the
  -- drive-less `HOMEPATH=\Users\<name>` (a backslash only where `own_path` allows
  -- it). The tail of a Windows path is seen again after the first pass; its
  -- `[User]` is skipped.
  if lower:find("home", 1, true) then
    mask_profiles("[\\/][Hh][Oo][Mm][Ee][\\/]+", true)
  end
  if lower:find("users", 1, true) then
    mask_profiles("[\\/][Uu][Ss][Ee][Rr][Ss][\\/]+", true)
  end

  --- The character before must be a separator, so the doubled backslashes of a
  --- JSON-escaped `C:\\Users` are not mistaken for a UNC path. A comma, a
  --- semicolon and an opening bracket or tag are separators; a colon is not.
  local unc_lead = PATH_LEAD
  ---@param prefix string
  ---@param host string
  ---@param sep? string  the separator behind a host that has a share
  ---@return string|nil
  local function mask_unc(prefix, host, sep)
    -- `\\.\pipe\x` is a device path, not a host.
    if host == "." then
      return nil
    end
    counts.unc = counts.unc + 1
    record(sink, "[Host]", host)
    return prefix .. "[Host]" .. (sep or "")
  end
  if text:find("\\\\", 1, true) then
    -- `\\host\share`, and `\\\\host\\share` as JSON writes it.
    for _, slashes in ipairs({ "\\\\\\\\", "\\\\" }) do
      text = text:gsub("(" .. unc_lead .. slashes .. ")([%w%._%-]+)([\\/])", mask_unc)
    end
    -- The long form, `\\?\UNC\host\share` (`\\.\UNC\` too), plain and as JSON writes it.
    for _, form in ipairs({ { "\\\\\\\\", "\\\\" }, { "\\\\", "\\" } }) do
      local marker, sep = form[1], form[2]
      text = text:gsub(
        "("
          .. unc_lead
          .. marker
          .. "[?.]"
          .. sep
          .. "[Uu][Nn][Cc]"
          .. sep
          .. ")([%w%._%-]+)([\\/])",
        mask_unc
      )
    end
    -- A host without a share (`LOGONSERVER=\\DC01`): whitespace has to follow, and
    -- the name has two characters at least, so a regex `\\d` is none.
    text = text:gsub("(" .. unc_lead .. "\\\\)([%w%._%-][%w%._%-]+)%f[%s]", mask_unc)
  end

  text = gsub_urls(text, function(scheme, host)
    -- Punctuation behind a host ("(https://www.example.com) ok") is not part of it.
    local name, tail = host:match("^(.-)([%.,;:!%)]*)$")
    local bare = name:gsub(":%d+$", ""):lower()
    if bare == "" or bare:find("^%[") or bare == "localhost" or bare:find("^127%.") then
      return nil
    end
    if is_kept_host(name) then
      return nil
    end
    counts.hosts = counts.hosts + 1
    record(sink, "[Host]", name)
    return scheme .. "[Host]" .. tail
  end)

  local source = text
  text = text:gsub("()%f[%d](%d+)%.(%d+)%.(%d+)%.(%d+)()%f[%D]", function(pos, a, b, c, d, after)
    local o = { tonumber(a), tonumber(b), tonumber(c), tonumber(d) }
    for _, n in ipairs(o) do
      if n > 255 then
        return nil
      end
    end
    if o[1] == 127 or (o[1] == 0 and o[2] == 0 and o[3] == 0 and o[4] == 0) then
      return nil
    end
    -- A version has no port: "Remote server 85.12.34.57:8732" is a connection.
    if
      not source:find("^:%d", after)
      and is_version_like(source:sub(math.max(1, pos - 32), pos - 1))
    then
      return nil
    end
    counts.ipv4 = counts.ipv4 + 1
    record(sink, "[IP]", a .. "." .. b .. "." .. c .. "." .. d)
    return "[IP]"
  end)

  text, counts.mac = redact_macs(text, sink)

  -- IPv6: a token of hex groups and colons that really is one -- `::` with at
  -- least two groups around it, or all eight groups. `std::string`, a clock
  -- time `10:15:30:123`, `12:34:56` and a lone `::1` are not.
  text = text:gsub("%f[%x:][%x:]+%f[^%x:]", function(token)
    if not token:find(":", 1, true) then
      return nil
    end
    local groups, valid = 0, true
    for group in token:gmatch("[^:]+") do
      if #group > 4 or group:find("%X") then
        valid = false
        break
      end
      groups = groups + 1
    end
    if not valid then
      return nil
    end
    local compressed = token:find("::", 1, true) ~= nil
    if (compressed and groups >= 2 and groups <= 7) or (not compressed and groups == 8) then
      counts.ipv6 = counts.ipv6 + 1
      record(sink, "[IP]", token)
      return "[IP]"
    end
    return nil
  end)

  return text:sub(2, -2), counts
end

--- What `M.redact` leaves in the place of what it masked, and `ki.lua` after it.
--- Used to notice an AI answer that echoes one back.

return M
