-- TESTS/cross_batch_argv_spec.lua -- cross.batch_argv: which argument lists may start a Windows
-- batch file. Nothing is started: the module only looks at strings. The words are made-up names.
---@diagnostic disable: missing-fields

return function(H)
  local eq, ok = H.eq, H.ok

  local key = "lib.nvim.cross.platform.is_windows"
  local saved_platform = package.loaded[key]
  local saved_module = package.loaded["lib.nvim.cross.batch_argv"]
  local windows = true
  package.loaded[key] = function()
    return windows
  end
  package.loaded["lib.nvim.cross.batch_argv"] = nil

  -- what is on PATH: made up as well
  local on_path = {}
  local saved_exepath = rawget(vim.fn, "exepath")
  vim.fn.exepath = function(name)
    return on_path[name] or ""
  end

  local okrun, err = pcall(function()
    local batch = require("lib.nvim.cross.batch_argv")
    local SHIM = "C:/x/bin/tool.cmd"

    local function passes(argv, why)
      local allowed, reason = batch.check(argv)
      ok(allowed, why .. " -- refused with: " .. tostring(reason))
    end
    local function refused(argv, why)
      local allowed, reason = batch.check(argv)
      eq(allowed, false, why)
      ok(type(reason) == "string" and reason ~= "", why .. ": a reason is given")
    end

    for _, name in ipairs({ "a.cmd", "a.CMD", "a.bat", "a.Bat", "a.cmd.", "a.cmd ", "C:\\x\\a.cmd" }) do
      ok(batch.is_batch(name), name .. " is a batch file")
    end
    for _, name in ipairs({ "a.exe", "node", "a.cmd.js", "cmd", "a.ps1" }) do
      ok(not batch.is_batch(name), name .. " is none")
    end

    passes({ SHIM, "--write", "C:/x/src/a.ts" }, "a plain name")
    passes({ SHIM, "--write", "C:/x/my dir/a b.ts" }, "a blank in an argument")
    passes({ SHIM, "--write", "C:/x/my (old) dir/a.ts" }, "parentheses inside a quoted argument")
    passes({ SHIM, "--write", "C:/x/a,b;c=d@e~f'g#h$i{j}[k].ts" }, "punctuation cmd.exe passes on")
    passes({ "C:/my tools/tool.cmd", "--write", "C:/x/a.ts" }, "a blank in the program path alone")

    -- every character, alone in a name that has nothing else of note
    for _, char in ipairs({ "^", "%", "!", "&", "|", "<", ">", '"', "\n", "\r", "\t", "\0", "\127" }) do
      local label = ("%q"):format(char)
      refused({ SHIM, "--write", "C:/x/a" .. char .. "b.ts" }, label .. " in an argument")
      refused({ SHIM, "--write", "C:/x/a " .. char .. " b.ts" }, label .. " in a quoted argument")
      refused({ "C:/x" .. char .. "y/tool.cmd", "--version" }, label .. " in the program path")
    end

    refused({ SHIM, "C:/x/a(1).ts" }, "parentheses in an argument libuv leaves bare")
    refused({ "C:/x(1)/tool.cmd" }, "parentheses in the program path")
    refused({ "C:/x (1)/tool.cmd" }, "parentheses in a quoted program path")
    refused({ "C:/x,y/tool.cmd" }, "a comma in a bare program path")
    refused({ "C:/x;y/tool.cmd" }, "a semicolon in a bare program path")
    refused({ "C:/x=y/tool.cmd" }, "an equals sign in a bare program path")
    refused({ "C:/my tools/@s/tool.cmd" }, "an at sign in a quoted program path")
    refused({ "C:/my tools/tool.cmd", "C:/x/a b.ts" }, "blanks in the program path and an argument")
    refused({ SHIM, "ok.ts", "C:/x/a&b.ts" }, "a later argument counts too")
    refused({ SHIM, nil, "C:/x/a&b.ts" }, "a hole does not hide what follows")
    refused({ SHIM, 1 }, "an argument that is no string")
    refused({}, "no program")

    local _, reason = batch.check({ SHIM, "--write", "C:/x/a&b.ts" })
    ok(reason:find("argument 2", 1, true), "the argument is named: " .. reason)
    ok(reason:find("`&`", 1, true), "and the character: " .. reason)
    _, reason = batch.check({ SHIM, "a\nb" })
    ok(not reason:find("\n", 1, true), "the message stays on one line")

    -- libuv decodes these when it builds the command line: E0 81 A1 is read as `a`, E0 80 A6 as
    -- `&`. Spelled with numbers, so that this file holds no such bytes itself.
    local overlong3 = string.char(0xE0, 0x81, 0xA1)
    local overlong4 = string.char(0xF0, 0x80, 0x81, 0xA1)
    for label, bytes in pairs({ three = overlong3, four = overlong4 }) do
      refused({ SHIM, "--write", "C:/x/" .. bytes .. ".ts" }, label .. " bytes for one in a name")
      refused({ "C:/x" .. bytes .. "/tool.cmd" }, label .. " bytes for one in the program path")
    end
    -- the same lead bytes in their proper use
    passes({ SHIM, "C:/x/\224\164\185\240\159\152\128.ts" }, "Devanagari and an emoji")

    -- blanks beyond ASCII: libuv leaves the word bare, cmd.exe ends the program name there. In an
    -- argument they arrive as they are.
    for _, code in ipairs({
      0x85,
      0xA0,
      0x1680,
      0x180E,
      0x2000,
      0x200A,
      0x2028,
      0x2029,
      0x202F,
      0x205F,
      0x3000,
    }) do
      local blank, label = vim.fn.nr2char(code, true), ("U+%04X"):format(code)
      refused({ "C:/my" .. blank .. "tools/tool.cmd", "a.ts" }, label .. " in a bare program path")
      passes(
        { "C:/my big" .. blank .. "tools/tool.cmd", "a.ts" },
        label .. " in a quoted program path"
      )
      passes({ SHIM, "C:/x/a" .. blank .. "b.ts" }, label .. " in an argument")
      local head = { "cmd.exe", "/c", "start", "", "C:/my" .. blank .. "tools/e.exe" }
      eq(batch.check_cmd(head), false, label .. " in the program path behind start")
    end
    for _, code in ipairs({ 0x84, 0xA1, 0xE4, 0x200B, 0x2027, 0x2030, 0x3001, 0xFEFF }) do
      local char = vim.fn.nr2char(code, true)
      passes(
        { "C:/my" .. char .. "tools/tool.cmd" },
        ("U+%04X is no blank to cmd.exe"):format(code)
      )
    end

    -- words that go unquoted onto a `cmd /c` line
    ok(batch.check_words({ "run", "dev:server", "--port=3000", 5 }), "plain words")
    ok(batch.check_words({}), "no words")
    for _, word in ipairs({ "a&b", "a b & c", "%x%", '"a"', "a(1)", "a\nb", "x" .. overlong3 }) do
      local allowed, why = batch.check_words({ "ok", word })
      eq(allowed, false, ("%q as a word of a shell line"):format(word))
      ok(why:find("argument 2", 1, true), "the word is named: " .. tostring(why))
    end

    -- a command line of cmd.exe itself: libuv quotes the words with white space
    local head = { "cmd.exe", "/c", "start", "" }
    local function line(...)
      return vim.list_extend(vim.list_slice(head), { ... })
    end
    ok(batch.check_cmd(line("C:/my tools/e.exe", "--cmd", "set rtp^=/x", "lua f('a & b')")))
    ok(batch.check_cmd(line("C:/x/e.exe", "a=b", "[[x]]")), "delimiters behind the program")
    for _, case in ipairs({
      { line("C:/x/e.exe", "a&b"), "an ampersand in a bare word" },
      { line("C:/x/e.exe", "a^b"), "a caret in a bare word" },
      { line("C:/x(1)/e.exe"), "parentheses in a bare program path" },
      { line("C:/x,y/e.exe"), "a comma in the program path behind start" },
      { line("C:/x/e.exe", "a %x% b"), "a variable inside quotes" },
      { line("C:/x/e.exe", 'say "a"'), "a quote" },
      { line("C:/x/e.exe", "a\nb"), "a line break" },
      { line("C:/x/" .. overlong3 .. ".exe"), "overlong bytes" },
      { { "cmd.exe", "/c", "C:/my tools/e.exe", "a b" }, "a quoted first word" },
      { { "cmd.exe", "/d", "/s", "/c", "a|b" }, "behind several switches" },
    }) do
      eq(batch.check_cmd(case[1]), false, case[2])
    end

    -- switches: what hangs on one is part of the command, `/c` ends them
    ok(batch.check_cmd({ "cmd.exe", "/d/c", "dir" }), "two switches in one word")
    ok(batch.check_cmd({ "cmd.exe", "/V:OFF", "/C", "dir" }), "a switch with a value")
    ok(
      batch.check_cmd({ "cmd.exe", "/v:off/c", "/x", "a;b" }),
      "`/c` behind a value ends the switches too: `/x` is the program"
    )
    for _, case in ipairs({
      { { "cmd.exe", "/ca&b" }, "a command that hangs on /c" },
      { { "cmd.exe", "/d/ca&b" }, "and behind another switch" },
      { { "cmd.exe", "/c", "/a&b" }, "a word behind /c that looks like a switch" },
      { { "cmd.exe", "/c", "/a", "a&b" }, "and the word after that" },
    }) do
      eq(batch.check_cmd(case[1]), false, case[2])
    end

    -- `start`: options stand on both sides of the title, which is the first word in quotes
    for _, before in ipairs({
      { "/wait" },
      { "/wait", "" },
      { "", "/b", "/wait" },
      { "a title" },
      { "/d", "C:/x", "" },
      { "/d", "C:/my dir", "a title", "/min" },
      { "/NODE", "1", "" },
    }) do
      local words = vim.list_extend({ "cmd.exe", "/c", "start" }, before)
      local label = "start " .. vim.inspect(before)
      local good = vim.list_extend(vim.deepcopy(words), { "C:/x/e.exe", "a;b" })
      ok(batch.check_cmd(good), label .. ": a plain program, delimiters behind it")
      local bad = vim.list_extend(vim.deepcopy(words), { "C:/x;y/e.exe" })
      eq(batch.check_cmd(bad), false, label .. ": a semicolon in the program path")
    end
    eq(
      batch.check_cmd({ "cmd.exe", "/c", "start", "/d", "C:/x;y", "", "e.exe" }),
      false,
      "a semicolon in the value of an option"
    )

    -- a name that is looked up: vim.system and jobstart start what exepath() finds
    on_path = {
      tool = "C:\\x\\bin\\tool.CMD",
      ["C:/x/bin/tool"] = "C:\\x\\bin\\tool.cmd",
      blank = "C:\\my tools\\blank.cmd",
      ["blank.cmd"] = "C:\\my tools\\blank.cmd",
      amp = "C:\\a&b\\amp.cmd",
      node = "C:\\x\\node.exe",
    }
    passes({ "tool", "C:/x/a.ts" }, "a bare name of a batch file, a plain word")
    passes({ "node", "C:/x/a&b.ts" }, "a bare name of an .exe")
    passes({ "blank", "C:/x/a.ts" }, "a batch file in a folder with a blank")
    refused({ "tool", "C:/x/a&b.ts" }, "a bare name of a batch file")
    refused({ "C:/x/bin/tool", "C:/x/a&b.ts" }, "a path without the extension")
    refused({ "blank", "a b" }, "blanks in the path found and in an argument")
    refused({ "blank.cmd", "a b" }, "the same for a name with its extension")
    refused({ "amp" }, "a character of the path found")
    refused({ SHIM, "a&b" }, "a batch file that is not found is judged by its name")

    -- no batch file, or no Windows: nothing to say
    passes({ "C:/x/node.exe", "C:/x/a&b.ts" }, "a program that is no batch file")
    passes({ "lib-nvim-no-prettier", "C:/x/a&b.ts" }, "a bare name that is not found")
    windows = false
    passes({ SHIM, "/x/a&b.ts" }, "not on Windows")
    passes({ "tool", "/x/a&b.ts" }, "nor for a bare name")
  end)

  rawset(vim.fn, "exepath", saved_exepath)
  package.loaded[key] = saved_platform
  package.loaded["lib.nvim.cross.batch_argv"] = saved_module
  assert(okrun, err)
end
