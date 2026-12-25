-- TESTS/fs_ask_program_file_uri_spec.lua -- fs.open.ask_program: a `file:` address is asked about like the path it
-- stands for, first the computer, then the program. The disk and the dialog are replaced, nothing is opened.

return function(H)
  local eq, ok = H.eq, H.ok
  local ask_program = require("lib.nvim.fs.open.ask_program")
  local foreign_host = require("lib.nvim.fs.foreign_host")

  local asked, looks, given, uis = {}, {}, {}, { {} }
  local files = {} ---@type table<string, integer>  the files that are there, with their mode
  local function open(...)
    given[#given + 1] = select("#", ...)
    return true
  end

  ---Ask about `address` and give `answers` to the questions, one after the other.
  ---@return string kinds  "computer", "program", "unclear", as they were asked
  local function kinds(address, system, answers, opts)
    asked, looks, given = {}, {}, {}
    local result = ask_program(
      address,
      open,
      nil,
      vim.tbl_extend("keep", opts or {}, { system = system, own = {} })
    )
    eq(result, #asked == 0 and true or nil, system .. ": returned for " .. address)
    local out = {}
    local at = 1
    while asked[at] do
      local text = asked[at].text
      if text:find("^This is on another computer") then
        out[at] = "computer"
        eq(table.concat(looks, " "), "", "no look before the answer: " .. address)
      else
        out[at] = text:find("^It is not clear") and "unclear" or "program"
      end
      ok(asked[at].opts.unprompted, "a question that starts on No and takes no key typed ahead")
      eq(#given, 0, "nothing is opened while a question is open: " .. address)
      asked[at].answer(answers[at] ~= false)
      at = at + 1
    end
    return table.concat(out, " ")
  end

  local real_stat = vim.uv.fs_stat
  H.with_patched(vim.api, "nvim_list_uis", function()
    return uis
  end, function()
    H.with_patched(vim.uv, "fs_stat", function(path, ...)
      if type(path) == "string" and foreign_host(path) then
        looks[#looks + 1] = path
        return nil
      end
      if files[path] then
        return { type = "file", mode = files[path] }
      end
      return real_stat(path, ...)
    end, function()
      H.with_patched(require("lib.nvim.ui.dialog"), "yesno", function(text, _, answer, opts)
        asked[#asked + 1] = { text = text, answer = answer, opts = opts }
      end, function()
        -- on another computer: two questions, and the second no counts
        for _, system in ipairs({ "windows", "wsl", "other" }) do
          for _, address in ipairs({
            "file://far/s/a.exe",
            "FILE://far/s/a.EXE",
            "file://far/s/a%2Eexe",
            "file://far/s/a%252Eexe",
            "file://far/s/a#b.exe",
            "file://far/s/a.exe?x#y",
            "file://far/s/a.exe/x/..",
            "url:file://far/s/a.exe",
            "URL:url:FILE://far/s/a.exe",
            " file://far/s/a.exe",
            "\n\turl:file://far/s/a.exe",
          }) do
            eq(kinds(address, system, {}), "computer program", system .. ": " .. address)
            eq(#given, 1, "two times yes opens it")
            eq(given[1], 0, "as the caller has it")
            eq(kinds(address, system, { true, false }), "computer program")
            eq(#given, 0, "no to the program")
            eq(kinds(address, system, { false }), "computer")
            eq(#given, 0, "no to the computer")
            eq(
              kinds(address, system, {}, { host_asked = true }),
              "program",
              "the computer is agreed to"
            )
          end
          kinds("file://far/s/a#b.exe", system, {})
          ok(asked[2].text:find("\n//far/s/a#b.exe\n", 1, true), "the whole name as a path")
          eq(kinds("file://far/s/a.png", system, {}), "computer", system .. ": an image")
          eq(#given, 1)
          eq(kinds("\tfile://far/s/x.png", system, {}), "computer", system .. ": behind a tab")
          eq(kinds("url:file://far/s/x.png", system, { false }), "computer", system .. ": url:")
          eq(#given, 0)
          eq(kinds("file://far/s/a%00.png", system, {}), "computer unclear", system)
        end
        for _, address in ipairs({
          "file:////far/s/a.exe",
          "file:///%2Ffar/s/a.exe",
          "file:%2F%2Ffar/s/a.exe",
          "url:file:////far/s/a.exe",
        }) do
          for _, system in ipairs({ "windows", "wsl" }) do
            eq(kinds(address, system, {}), "computer program", system .. ": " .. address)
            ok(asked[2].text:find("//far/s/a.exe", 1, true), "the path with its computer")
          end
          eq(kinds(address, "other", {}), "program", "an ordinary path: " .. address)
        end

        -- another computer that only the system may find in it: escaped twice, or behind `localhost`
        for _, system in ipairs({ "windows", "wsl" }) do
          eq(kinds("file:///%252Ffar/s/a.png", system, { false }), "unclear", system)
          eq(#given, 0)
          eq(kinds("file://localhost//far/s/a.png", system, {}), "computer unclear", system)
        end
        eq(kinds("file:///%252Ffar/s/a.png", "other", {}), "", "an ordinary path")

        -- `localhost` where the computer belongs is this one
        for _, system in ipairs({ "windows", "wsl", "other" }) do
          for _, address in ipairs({
            "file://localhost/lib-none/a",
            "FILE://LOCALHOST/lib-none/a",
            "url:file://LocalHost/C:/d/a",
            " file:\\\\localhost\\C:\\d\\a",
          }) do
            eq(kinds(address .. ".png", system, {}), "", system .. ": " .. address)
            eq(#given, 1)
            eq(kinds(address .. ".exe", system, { false }), "program", system .. ": " .. address)
            eq(#given, 0)
          end
          -- nothing else is, and neither is what can lead on to a share
          for _, address in ipairs({
            "file://localhost//srv/s/a.png",
            "file://localhost/%2F%2Fsrv/s/a.png",
            "file://localhost/%5C%5Csrv/s/a.png",
            "file://localhost./c$/a.png",
            "file://localhost:80/c$/a.png",
            "file://me@localhost/c$/a.png",
            "file://127.0.0.1/c$/a.png",
            "file://l%6Fcalhost/c$/a.png",
          }) do
            eq(kinds(address, system, { false }), "computer", system .. ": " .. address)
            eq(#given, 0)
          end
        end
        for _, address in ipairs({
          "//localhost/c$/a.png",
          "file:////localhost/c$/a.png",
          "file:%2F%2Flocalhost/c$/a.png",
        }) do
          eq(kinds(address, "windows", { false }), "computer", address)
        end
        for _, system in ipairs({ "windows", "wsl" }) do
          local twice = "file://localhost/%252F%252Fsrv/s/a.png"
          eq(kinds(twice, system, { false }), "computer", system .. ": escaped twice")
        end

        -- only the computer: what gets the file runs nothing
        for _, system in ipairs({ "windows", "wsl", "other" }) do
          local only = { computer_only = true }
          eq(kinds("file://far/s/a.exe", system, {}, only), "computer", system .. ": computer_only")
          eq(#given, 1)
          eq(kinds("file://far/s/a.exe", system, { false }, only), "computer")
          eq(#given, 0)
          eq(kinds("file:///lib-none/a.exe", system, {}, only), "", system .. ": computer_only")
          eq(#given, 1)
          eq(kinds("/lib-none/a.exe", system, {}, only), "", "a path")
        end
        eq(
          kinds("file:///%252Ffar/s/a.png", "windows", { false }, { computer_only = true }),
          "unclear"
        )

        -- on this one
        for _, system in ipairs({ "windows", "wsl", "other" }) do
          for _, address in ipairs({
            "file:///lib-none/a.exe",
            "file:/lib-none/a.exe",
            "File:///lib-none/a%2Eexe",
            "file:///lib-none/a%252Eexe",
            "file:///lib-none/a#b.exe",
            "file:///lib-none/a.desktop",
            "file:///lib-none/a.exe/x/..",
            "file:///C:\\d\\a.exe",
            "url:file:///lib-none/a.exe",
            " URL:url:File:/lib-none/a.exe",
            "\tfile:///lib-none/a.exe",
          }) do
            eq(kinds(address, system, { false }), "program", system .. ": " .. address)
            eq(#given, 0)
            kinds(address, system, {})
            eq(#given, 1, "yes opens it")
          end
          for _, address in ipairs({
            "file:///lib-none/a.png",
            "file:///lib-none/a.exe.html",
            "https://example.com/a.exe",
            "url:https://example.com/a.exe",
            "url:file:///lib-none/a.png",
            "mailto:me@example.com",
            "www.example.com",
          }) do
            eq(kinds(address, system, {}), "", system .. ": not asked: " .. address)
            eq(#given, 1)
          end
          eq(kinds("file:///lib-none/a%00.png", system, { false }), "unclear", system)
          eq(#given, 0, "not opened without a word")
        end
        eq(kinds("file:///C:/d/a.exe", "windows", {}), "program")
        ok(asked[1].text:find("\nC:/d/a.exe\n", 1, true), "the path the address stands for")

        -- a script: the bit of the file counts, but not where Windows opens it; a type of Windows only there
        files = { ["/lib-none/run.sh"] = 493, ["/lib-none/notes.sh"] = 420 }
        eq(kinds("file:///lib-none/run.sh", "other", {}), "program")
        eq(kinds("file:///lib-none/notes.sh", "other", {}), "")
        eq(kinds("file:///lib-none/run.sh", "windows", {}), "")
        eq(kinds("file:///lib-none/run.sh", "wsl", {}), "")
        eq(kinds("file:///lib-none/a.pyw", "windows", {}), "program")
        eq(kinds("file:///lib-none/a.pyw", "wsl", {}), "program")
        eq(kinds("file:///lib-none/a.pyw", "other", {}), "")

        -- a file that is really called that is a path as before
        files = { ["file:notes.exe"] = 420, ["file:notes.txt"] = 420 }
        eq(kinds("file:notes.exe", "other", {}), "program")
        ok(asked[1].text:find("/file:notes.exe\n", 1, true), "asked about under its name")
        eq(kinds("file:notes.txt", "other", {}), "")
        files = {}

        -- an address that has no path
        H.with_patched(require("lib.nvim.uri"), "to_fname", function()
          error("Invalid URI")
        end, function()
          eq(kinds("file:///lib-none/a.png", "other", { false }), "unclear", "asked, not opened")
          eq(#given, 0)
        end)
        H.with_patched(require("lib.nvim.uri"), "to_fname", function()
          return "//elsewhere/s/a.png"
        end, function()
          eq(kinds("file://far/s/a.png", "windows", {}), "computer unclear", "another computer")
          eq(table.concat(looks, " "):find("elsewhere", 1, true), nil, "which nobody looks at")
        end)

        -- `open` asks about the same program: it is agreed to, but only then, and no other
        local inner
        local function again(path)
          asked, inner = {}, "not called"
          ask_program("file:////far/s/a.exe", function()
            inner = ask_program(path, open, nil, { system = "windows", host_asked = true })
            error("stop")
          end, nil, { system = "windows", own = {} })
          asked[1].answer(true)
          eq(pcall(asked[2].answer, true), false, "an error of `open` is passed on")
        end
        again("//far/s/a.exe")
        eq(#asked, 2, "asked once about the program")
        eq(inner, true)
        again("//far/s/b.exe")
        eq(#asked, 3, "another program is asked about")
        eq(inner, nil)
        eq(
          kinds("file:////far/s/a.exe", "windows", { true, false }),
          "computer program",
          "later again"
        )

        -- nobody to ask
        uis = {}
        given = {}
        local why
        eq(
          ask_program("file:///lib-none/a.exe", open, function(message)
            why = message
          end),
          false
        )
        eq(#given, 0)
        ok(why and why:find("a.exe", 1, true), "and it is said")
      end)
    end)
  end)
end
