-- TESTS/trash_names_spec.lua -- lib.nvim.fs.trash hands a file name over literally, whatever is in it.
--
-- The trash itself is never used: macOS runs an `osascript` that only records its arguments, the
-- Linux command line runs in a shell where `gio` and `trash-put` are such functions, and the
-- PowerShell text is read by a small tokenizer (and by a real PowerShell where there is one).

local NAMES = {
  "plain.txt",
  "with space äöü.txt",
  "~tilde.txt",
  "-dash.txt",
  "it's.txt",
  "a'b' c'.txt",
  "typo ‘a’ ‚b‛.txt",
  "$HOME ${HOME} $(echo x).txt",
  "`echo x`.txt",
  "a;b&c|d#e%f!.txt",
  "[a]{b,c}.txt",
}
-- not possible in a Windows file name
local POSIX_ONLY = { 'say "hi".txt', "back\\slash.txt", "star*?.txt", "two\nlines.txt" }

---@param H table
return function(H)
  local eq, ok = H.eq, H.ok
  local trash = require("lib.nvim.fs.trash")
  local run = require("lib.nvim.cross.run")
  local windows = vim.fn.has("win32") == 1

  local names = vim.deepcopy(NAMES)
  if not windows then
    vim.list_extend(names, POSIX_ONLY)
  end

  ---@param is { windows?: boolean, macos?: boolean, linux?: boolean }
  ---@return table trash  loaded for that platform
  local function on(is, fn)
    local set = {
      is_windows = is.windows or false,
      is_macos = is.macos or false,
      is_linux = is.linux or false,
      is_wsl = false,
    }
    local saved = { ["lib.nvim.fs.trash"] = trash }
    package.loaded["lib.nvim.fs.trash"] = nil
    for name, value in pairs(set) do
      local module = "lib.nvim.cross.platform." .. name
      saved[module] = require(module)
      package.loaded[module] = function()
        return value
      end
    end
    local passed, err = pcall(function()
      fn(require("lib.nvim.fs.trash"))
    end)
    for module, value in pairs(saved) do
      package.loaded[module] = value
    end
    if not passed then
      error(err, 0)
    end
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/bin", "p")
  local marker = dir .. "/args"

  ---@return string[] args  as the stand-in program got them
  local function recorded()
    local fd = io.open(marker, "rb")
    if not fd then
      return {}
    end
    local text = fd:read("*a")
    fd:close()
    os.remove(marker)
    return vim.split(text:gsub("%z$", ""), "%z")
  end

  -- ── macOS ───────────────────────────────────────────────────────────────
  if windows then
    H.skipped("trash: macOS arguments", "the stand-in is a shell script")
  else
    vim.fn.writefile({
      "#!/bin/sh",
      [[printf '%s\0' "$@" >"$LIB_TRASH_SPEC"]],
      'if [ -n "$LIB_TRASH_SPEC_FAIL" ]; then echo "no such file" >&2; exit 1; fi',
    }, dir .. "/bin/osascript")
    vim.fn.setfperm(dir .. "/bin/osascript", "rwxr-xr-x")
    vim.env.LIB_TRASH_SPEC = marker

    H.with_patched(vim.env, "PATH", dir .. "/bin:" .. vim.env.PATH, function()
      on({ macos = true }, function(mac)
        local script
        for _, name in ipairs(names) do
          local path = dir .. "/" .. name
          local done, err = mac.trash_blocking(path)
          eq(done, true, "macOS: " .. name .. ": " .. tostring(err))
          local args = recorded()
          eq(#args, 3, "macOS: -e, the script and the path: " .. name)
          eq(args[3], path, "macOS: the path is an argument: " .. name)
          script = script or args[2]
          eq(args[2], script, "macOS: the script does not depend on the name: " .. name)

          local answer
          mac.trash(path, function(a_ok, a_err)
            answer = { a_ok, a_err }
          end)
          vim.wait(5000, function()
            return answer ~= nil
          end, 5)
          eq(answer and answer[1], true, "macOS, async: " .. name)
          args = recorded()
          eq(args[2], script, "macOS, async: the same script: " .. name)
          eq(args[3], path, "macOS, async: the path is an argument: " .. name)
        end
        ok(script:find("on run argv", 1, true), "macOS: the script reads its arguments")

        mac.trash_blocking("-relative.txt")
        eq(recorded()[3], vim.uv.cwd() .. "/-relative.txt", "macOS: a relative name is no option")

        vim.env.LIB_TRASH_SPEC_FAIL = "1"
        local done, err = mac.trash_blocking(dir .. "/x")
        eq(done, false, "macOS: a failure is reported")
        ok(tostring(err):find("no such file", 1, true), "macOS: with its reason: " .. tostring(err))
        local answer
        mac.trash(dir .. "/x", function(a_ok, a_err)
          answer = { a_ok, a_err }
        end)
        vim.wait(5000, function()
          return answer ~= nil
        end, 5)
        vim.env.LIB_TRASH_SPEC_FAIL = nil
        eq(answer and answer[1], false, "macOS, async: a failure is reported")
        ok(tostring(answer and answer[2]):find("no such file", 1, true), "macOS, async: its reason")
        recorded()

        H.with_patched(vim.env, "PATH", dir, function()
          eq(mac.trash_blocking(dir .. "/x"), false, "macOS: no osascript is an error, not a crash")
        end)
      end)
    end)

    -- ── Linux: the line, in a shell with stand-ins for both programs ──────
    for _, tool in ipairs({ "gio", "trash-put" }) do
      on({ linux = true }, function(linux)
        local line
        H.with_patched(vim.fn, "executable", function(exe)
          return exe == tool and 1 or 0
        end, function()
          H.with_patched(run, "run_blocking", function(cmd)
            line = cmd
            return { code = 0, stderr = "" }
          end, function()
            for _, name in ipairs(vim.list_extend({ dir .. "/x" }, names)) do
              ok(linux.trash_blocking(name), tool .. ": " .. name)
              eq(vim.startswith(line, tool .. " "), true, tool .. ": the program")
              vim
                .system({
                  "sh",
                  "-c",
                  [[stand_in() { printf '%s\0' "$@" >"$LIB_TRASH_SPEC"; }; stand_in ]]
                    .. line:sub(#tool + 2),
                }, { cwd = dir })
                :wait()
              local args = recorded()
              eq(args[#args], name, tool .. ": the name arrives as it is")
              eq(args[#args - 1], "--", tool .. ": and is no option")
              eq(#args, tool == "gio" and 3 or 2, tool .. ": one argument")
            end
          end)
        end)
      end)
    end
    vim.env.LIB_TRASH_SPEC = nil
  end

  -- ── Windows: the name is one string literal of the PowerShell text ──────
  ---@param script string
  ---@param from integer  where the opening quote is
  ---@return string value
  ---@return integer after
  local function literal(script, from)
    local out, i = {}, from + 1
    while i <= #script do
      -- U+2018 to U+201B end a string as well as "'" does
      local quote = script:match("^'", i) or script:match("^\226\128[\152-\155]", i)
      if quote then
        i = i + #quote
        local second = script:match("^'", i) or script:match("^\226\128[\152-\155]", i)
        if not second then
          return table.concat(out), i
        end
        out[#out + 1] = quote
        i = i + #second
      else
        out[#out + 1] = script:sub(i, i)
        i = i + 1
      end
    end
    error("the string does not end: " .. script)
  end

  on({ windows = true }, function(win)
    local script
    H.with_patched(run, "run_blocking", function(cmd)
      script = cmd
      return { code = 0, stderr = "" }
    end, function()
      for _, name in ipairs(names) do
        script = require("lib.nvim.fs.trash.recycle_bin")._scripts({
          { path = name, is_dir = false },
        })[1].text
        local value, after = literal(script, assert(script:find("Path='", 1, true)) + #"Path=")
        eq(value, name, "Windows: the name arrives as it is")
        eq(
          vim.startswith(script:sub(after), ";IsDir=$false}); "),
          true,
          "Windows: nothing after it"
        )

        ok(win.restore_blocking(name), "Windows, restore: " .. name)
        local at = assert(script:find("$orig = '", 1, true)) + #"$orig = "
        value, after = literal(script, at)
        eq(value, name, "Windows, restore: the name arrives as it is")
        eq(script:sub(after, after), "\n", "Windows, restore: nothing after it")
      end
    end)
  end)

  vim.fn.delete(dir, "rf")
end
