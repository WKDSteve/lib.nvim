-- TESTS/fs_ask_program_scheme_spec.lua -- fs.open.ask_program: an address whose scheme decides what the system starts
-- is asked about; only http, https, mailto and www addresses written in full are opened at once. The disk, the dialog
-- and the opener are stand-ins, nothing is started.

return function(H)
  local eq, ok = H.eq, H.ok
  local ask_program = require("lib.nvim.fs.open.ask_program")
  local uv = vim.uv or vim.loop
  local SYSTEMS = { "windows", "wsl", "other" }

  -- what the plugins look at before they leave the question to lib.nvim
  eq(require("lib.nvim.fs.open.is_program").asks_schemes, true, "the mark for callers")

  local uis, files = { {} }, {}
  local real_stat = uv.fs_stat

  ---@return table seen  `asked` (the questions), `opened`, `notes`, `result`
  local function run(target, system, answer, opts, open)
    local seen = { asked = {}, opened = 0, notes = {} }
    local dialog = package.loaded["lib.nvim.ui.dialog"]
    package.loaded["lib.nvim.ui.dialog"] = {
      yesno = function(text, _, cb, how)
        ok(how.unprompted, "starts on No, keys typed before do not count")
        seen.asked[#seen.asked + 1] = text
        cb(answer == true)
      end,
    }
    local done, failure = pcall(function()
      H.with_patched(vim.api, "nvim_list_uis", function()
        return uis
      end, function()
        H.with_patched(uv, "fs_stat", function(path, ...)
          if files[path] then
            return { type = "file", mode = files[path] }
          end
          return real_stat(path, ...)
        end, function()
          seen.result = ask_program(target, function()
            seen.opened = seen.opened + 1
            if open then
              open()
            end
            return true
          end, function(message)
            seen.notes[#seen.notes + 1] = message
          end, vim.tbl_extend("force", { system = system, own = {} }, opts or {}))
        end)
      end)
    end)
    package.loaded["lib.nvim.ui.dialog"] = dialog
    if not done then
      error(failure, 0)
    end
    return seen
  end

  local function asked_once(target, system)
    local what = system .. ": " .. vim.inspect(target)
    local no = run(target, system, false)
    eq(#no.asked, 1, what .. ": one question")
    ok(no.asked[1]:find("^It is not clear what this names"), what .. ": as unclear")
    local shown = "\n" .. vim.fn.strtrans(target) .. "\n"
    ok(no.asked[1]:find(shown, 1, true), what .. ": shows the whole text")
    eq(no.opened, 0, what .. ": not opened on no")
    eq(no.result, nil, what .. ": the question is open")
    local yes = run(target, system, true)
    eq(#yes.asked, 1, what .. ": still one question")
    eq(yes.opened, 1, what .. ": opened on yes")
  end
  local function at_once(target, system, opts)
    local what = system .. ": " .. vim.inspect(target)
    local seen = run(target, system, false, opts)
    eq(#seen.asked, 0, what .. ": no question")
    eq(seen.opened, 1, what .. ": opened")
    eq(seen.result, true, what .. ": what `open` returned")
  end

  for _, system in ipairs(SYSTEMS) do
    for _, target in ipairs({
      "http://example.com",
      "https://example.com/a.exe?x=ms-settings:y#url:z",
      "HTTPS://example.com/%41%42",
      "hTTp://example.com:8080/x",
      "mailto:a@example.com",
      "MailTo:a@example.com?subject=x",
      "www.example.com/x",
      "www.example.com:8080/x",
    }) do
      at_once(target, system)
    end
    for _, target in ipairs({
      "ms-settings:display",
      "MS-Settings:display",
      "vscode://file/x",
      "vscode:x",
      "search-ms:query=x",
      "shell:startup",
      "javascript:alert(1)",
      "data:text/html,x",
      "ssh://far/x",
      "ftp://far/x.txt",
      "magnet:?xt=x",
      "localhost:3000",
      "foo://x/../../notes.md",
      -- not complete, or not alone
      "http:example.com",
      "https:/example.com",
      "https:\\\\example.com",
      "https:file:///C:/x.exe",
      "http+x://example.com",
      "mailto+x:a@example.com",
      "view-source:https://example.com",
      "www.a:b@example.com",
      "www.example.com:80@far/x",
      "www.x\\..\\calc.exe",
      "www.x/../calc.exe",
      "www.example.com\239\188\160far.example",
      "url:https://example.com",
      "URL:url:https://example.com",
      "url:mailto:a@example.com",
      "url:www.example.com",
      "url:vscode:x",
      " https://example.com",
      " ms-settings:display",
      "url: ms-settings:display",
    }) do
      asked_once(target, system)
    end
    -- a control character is no part of an address
    for _, target in ipairs({
      "ms-settings:a\nb",
      "\tvscode:x",
      "https://example.com/\1x",
      "https://example.com/\n",
      "vscode:x\0y",
      "url:https://example.com\r",
    }) do
      local seen = run(target, system, true)
      local what = system .. ": " .. vim.inspect(target)
      eq(#seen.asked, 0, what .. ": no question")
      eq(seen.opened, 0, what .. ": not opened")
      eq(#seen.notes, 1, what .. ": it is said")
      eq(seen.result, false, what)
      ok(not seen.notes[1]:find("%c"), what .. ": the message shows it escaped")
    end
    -- nobody to ask
    uis = {}
    local alone = run("vscode:x", system, true)
    eq(alone.result, false, system .. ": nobody to ask")
    eq(alone.opened, 0, system .. ": nobody to ask, not opened")
    eq(#alone.notes, 1, system .. ": nobody to ask, and it is said")
    at_once("https://example.com", system)
    uis = { {} }
    -- a browser that is started itself runs nothing
    at_once("vscode:x", system, { computer_only = true })
    -- the caller's own question about the same address is answered already
    local inner
    local outer = run("ssh://far/x", system, true, nil, function()
      inner = run("ssh://far/x", system, false)
    end)
    eq(#outer.asked, 1, system .. ": asked once")
    eq(#inner.asked, 0, system .. ": not again from `open`")
    eq(inner.opened, 1, system .. ": opened there")
    run("ssh://far/x", system, true, nil, function()
      inner = run("ssh://far/y", system, false)
    end)
    eq(#inner.asked, 1, system .. ": another address is asked about")
    eq(inner.opened, 0, system .. ": and not opened on no")
  end

  -- what a handler of Windows may drop in front of the scheme
  for _, system in ipairs({ "windows", "wsl" }) do
    for _, front in ipairs({ '"', "'", "<", "(", "\239\187\191", "\194\160", "\194\171", "\"' " }) do
      asked_once(front .. "ms-settings:display", system)
      asked_once(front .. "https://example.com", system)
    end
  end

  -- `cross.open_default` puts in the value of a variable, and an empty one leaves a scheme at the start
  local before = vim.env.LIB_ASK_SCHEME
  vim.env.LIB_ASK_SCHEME = "vscode"
  local expanded, failure = pcall(function()
    for _, system in ipairs(SYSTEMS) do
      for _, target in ipairs({
        "$LIB_ASK_SCHEME:x",
        "${LIB_ASK_SCHEME}:x",
        "%LIB_ASK_SCHEME%:x",
        "ms${LIB_ASK_SCHEME}:x",
      }) do
        asked_once(target, system)
      end
      at_once("$LIB_ASK_SCHEME/note.txt", system)
    end
  end)
  vim.env.LIB_ASK_SCHEME = before
  if not expanded then
    error(failure, 0)
  end

  -- a file with a colon in its name stays a file where a name may have one
  local plain, run_bit = tonumber("100644", 8), tonumber("100755", 8)
  files = {
    ["note:1.md"] = plain,
    ["ab:c.txt"] = plain,
    ["/d/note:1.md"] = plain,
    ["ab:run"] = run_bit,
    ["ms-settings:display"] = plain,
    ["vscode://file/x"] = plain,
    ["shell:startup/../x.md"] = plain,
    ["note:1..2.md"] = plain,
    ["/x.txt"] = plain,
  }
  for _, name in ipairs({ "note:1.md", "ab:c.txt", "/d/note:1.md" }) do
    at_once(name, "other")
    at_once(name, "wsl")
  end
  at_once("note:1..2.md", "other")
  local program = run("ab:run", "other", false)
  ok(program.asked[1]:find("^The system runs this file"), "a program of such a name is one")
  -- with a folder in front it is a path, there or not
  for _, name in ipairs({ "/d/gone:1.md", "./gone:1.md", "../gone:1.md", "~/gone:1.md" }) do
    for _, system in ipairs(SYSTEMS) do
      at_once(name, system)
    end
  end
  for _, name in ipairs({ "C:\\d\\a.txt", "C:/d/a.txt", "a.txt" }) do
    at_once(name, "windows")
  end
  -- on Windows only a stream can be called that, and the handler reads the address
  asked_once("ms-settings:display", "windows")
  -- folders "vscode:" and "file" do not make a file of an address, and nothing takes `url:` off outside Windows
  for _, system in ipairs(SYSTEMS) do
    asked_once("vscode://file/x", system)
    asked_once("shell:startup/../x.md", system)
  end
  asked_once("url:/x.txt", "other")
  at_once("url:C:\\d\\a.txt", "windows")
end
