-- TESTS/git_safe_calls_spec.lua — every place in lua/ that starts git goes through lib.nvim.git.safe
--
-- Reads the sources, starts nothing. A line that names the git program is taken for a start; the ones that are none,
-- or that need no switches, are listed below with the reason.

return function(H)
  local root = vim.fn.getcwd()

  -- file -> { text of the line (plain), how often, why }
  local EXCEPTIONS = {
    ["lua/lib/nvim/git/commit_ref.lua"] = {
      { '"git fetch timed out"', 1, "a message" },
      { '"git fetch failed (exit code %d)"', 1, "a message" },
      { '"git show failed"', 1, "a message" },
    },
    ["lua/lib/nvim/git/safe.lua"] = {
      { '"file", "git", "ssh"', 1, "the name of a transport" },
    },
    ["lua/lib/nvim/contract/doc/init.lua"] = {
      {
        'return { "git", "-C", plugin_root, "rev-parse", "--show-toplevel", "--short", "HEAD" }',
        1,
        "rev-parse of HEAD in the plugin's own folder: git starts no program for it",
      },
    },
    ["lua/lib/nvim/cross/bash/init.lua"] = {
      { 'io.exepath("git")', 1, "asks where the program is, starts nothing" },
      { 'executable.exists("git")', 1, "asks whether the program is there, starts nothing" },
      {
        'local program = git and git:lower():match("%.exe$") and git or "git"',
        1,
        "started with --exec-path only: prints a path compiled into git, reads no repository",
      },
    },
  }
  -- The name as data: a menu entry, an icon.
  local DATA = {
    "^lua/lib/nvim/contextmenu/catalog/data/",
    "^lua/lib/nvim/crossfeature/data%.lua$",
    "^lua/lib/nvim/ui/icons/data%.lua$",
    "^lua/lib/vim/git/init%.lua$",
  }

  local function sources()
    local list = {}
    for name, kind in vim.fs.dir(root .. "/lua", { depth = math.huge }) do
      if kind == "file" and name:sub(-4) == ".lua" then
        list[#list + 1] = "lua/" .. name:gsub("\\", "/")
      end
    end
    table.sort(list)
    return list
  end

  --- The lines of a text that name the git program: `"git"`, `'git'`, a command line `"git ..."`, `git.exe`.
  local function starts(text)
    local out = {}
    local n = 0
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do
      n = n + 1
      local code = line:gsub("^%s*%-%-.*$", "")
      if
        code:find("[\"']git[\"']")
        or code:find("[\"']git%.exe[\"']")
        or code:find("[\"'%[]git %-?%-?%l[%l%-]*[%s\"'%]]")
      then
        out[#out + 1] = { n = n, line = code }
      end
    end
    return out
  end

  H.eq(#starts('vim.system({ "git", "log" })'), 1, "the search finds an argv")
  H.eq(#starts("vim.fn.system('git log -1')"), 1, "... and a command line")
  H.eq(#starts('-- vim.system({ "git" })'), 0, "... but no comment")

  local seen = {}
  for _, file in ipairs(sources()) do
    local fd = assert(io.open(root .. "/" .. file, "rb"))
    local text = fd:read("*a")
    fd:close()
    local data = false
    for _, pattern in ipairs(DATA) do
      data = data or file:find(pattern) ~= nil
    end
    if file == "lua/lib/nvim/git/init.lua" then
      -- The one module that starts git. Its runners take what `git_argv` built, and `git_argv` asks `safe`.
      for _, hit in ipairs(starts(text)) do
        local fine = hit.line:find("git_argv(", 1, true) ~= nil
          or hit.line:find('^%s*git_cmd or "git",$') ~= nil
          or hit.line:find('_argv%(.*git_cmd or "git"%)') ~= nil
          or hit.line:find('git_cmd == "git"', 1, true) ~= nil
          or hit.line:find("failure_message(", 1, true) ~= nil
          or hit.line:find("git_error(", 1, true) ~= nil
          or (hit.line:find('"git [%l%-]+[: ]') ~= nil and not hit.line:find('[{]%s*"git'))
          or hit.line:find('return nil, "git ', 1, true) ~= nil
        H.ok(fine, ("%s:%d starts git without git_argv: %s"):format(file, hit.n, hit.line))
      end
      local code = ("\n" .. text):gsub("\n%s*%-%-[^\n]*", "")
      H.eq(code:find("{ git_cmd or", 1, true), nil, file .. ": no argv is built by hand")
      H.eq(code:find("{ bin,", 1, true), nil, file .. ": no argv is built by hand")
      local _, built = text:gsub("safe%.args%(", "")
      H.eq(built, 1, file .. ": git_argv is where the switches come in")
      for call in text:gmatch("[^%w_]git_argv%(%s*([^,%)]*)") do
        H.ok(
          call == "purpose"
            or call == '"read"'
            or call == '"act"'
            or call == 'untrusted and "fetch" or "act"'
            or call:find("^safe%.purpose%(") ~= nil,
          ("%s: git_argv is told what the call is for, got %s"):format(file, call)
        )
      end
    elseif not data then
      for _, hit in ipairs(starts(text)) do
        local allowed = false
        for _, exception in ipairs(EXCEPTIONS[file] or {}) do
          if hit.line:find(exception[1], 1, true) then
            allowed = true
            local key = file .. "\0" .. exception[1]
            seen[key] = (seen[key] or 0) + 1
          end
        end
        H.ok(
          allowed,
          ("%s:%d names git: run it through lib.nvim.git (or lib.nvim.git.safe), or list it here with a reason: %s"):format(
            file,
            hit.n,
            vim.trim(hit.line)
          )
        )
      end
      -- a switch of the list, written out somewhere else
      if file ~= "lua/lib/nvim/git/safe.lua" then
        for _, switch in ipairs({
          "core.hooksPath=",
          "core.fsmonitor=",
          "log.showSignature=",
          "--no-textconv",
          "--no-ext-diff",
          "protocol.ext.allow=",
        }) do
          H.eq(
            text:find('"' .. switch, 1, true),
            nil,
            file .. ": " .. switch .. " belongs into safe"
          )
        end
      end
    end
  end
  for file, list in pairs(EXCEPTIONS) do
    for _, exception in ipairs(list) do
      H.eq(seen[file .. "\0" .. exception[1]], exception[2], file .. ": an exception that is used")
    end
  end
end
