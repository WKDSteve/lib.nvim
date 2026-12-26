-- TESTS/fs_ask_program_url_prefix_spec.lua -- fs.open.ask_program: `url:` in front of a path is no way around the two
-- questions, since the handler of Windows takes it off and opens the rest. The disk and the dialog are replaced,
-- nothing is opened.

return function(H)
  local eq, ok = H.eq, H.ok
  local ask_program = require("lib.nvim.fs.open.ask_program")
  local foreign_host = require("lib.nvim.fs.foreign_host")

  ---@return string kinds  "computer", "program", as they were asked, answered with no at the end
  ---@return integer opened
  ---@return integer arguments  given to `open` in all: it keeps the text its caller has, none comes back
  ---@return string questions  their texts
  local function kinds(target, answers, system, files)
    local asked, opened, looks, arguments = {}, 0, {}, 0
    local real_stat = vim.uv.fs_stat
    H.with_patched(vim.api, "nvim_list_uis", function()
      return { {} }
    end, function()
      H.with_patched(vim.uv, "fs_stat", function(path, ...)
        if files and files[path] then
          return { type = "file", mode = files[path] }
        end
        if type(path) == "string" and foreign_host(path) then
          looks[#looks + 1] = path
          return nil
        end
        return real_stat(path, ...)
      end, function()
        H.with_patched(require("lib.nvim.ui.dialog"), "yesno", function(text, _, answer)
          asked[#asked + 1] = { text = text, answer = answer }
        end, function()
          ask_program(target, function(...)
            opened, arguments = opened + 1, arguments + select("#", ...)
            return true
          end, nil, { system = system or "windows", own = {} })
          local at = 1
          while asked[at] do
            if asked[at].text:find("^This is on another computer") then
              eq(#looks, 0, "no look at the other computer before the answer: " .. target)
              asked[at].kind = "computer"
            else
              asked[at].kind = "program"
            end
            asked[at].answer(answers ~= nil and answers[at] == true)
            at = at + 1
          end
        end)
      end)
    end)
    local out = vim.tbl_map(function(a)
      return a.kind
    end, asked)
    local texts = vim.tbl_map(function(a)
      return a.text
    end, asked)
    return table.concat(out, " "), opened, arguments, table.concat(texts, "\n")
  end

  for _, target in ipairs({
    [[url:C:\lib-none\x.exe]],
    [[URL:url:C:\lib-none\x.bat]],
    [[url: C:\lib-none\x.exe]],
    [[url:"C:\lib-none\x.exe"]],
    "  url:C:/lib-none/x.exe",
  }) do
    local asked, opened = kinds(target)
    eq(asked, "program", "asked like the path: " .. target)
    eq(opened, 0, "nothing opened on no: " .. target)
  end

  for _, target in ipairs({
    [[url:\\lib-far\share\x.exe]],
    [[Url:url:\\lib-far\share\x.exe]],
    [[url: \\lib-far\share\x.exe]],
    [[url:"\\lib-far\share\x.exe"]],
    "url://lib-far/share/x.exe",
  }) do
    local asked, opened = kinds(target)
    eq(asked, "computer", "the computer first: " .. target)
    eq(opened, 0, "nothing opened on no: " .. target)
  end

  local both, after = kinds([[url:\\lib-far\share\x.exe]], { true, true })
  eq(both, "computer program", "then the program")
  eq(after, 1, "two yes open it once")

  for _, target in ipairs({
    "url:https://example.com/a.exe",
    [[url:C:\lib-none\x.png]],
    "url:mailto:a@b.example",
  }) do
    local asked, opened = kinds(target)
    eq(asked, "", "nothing to ask: " .. target)
    ok(opened == 1, "opened: " .. target)
  end

  -- WSL: what is left may be a file of Linux, but the handler of Windows gets the whole text and reads a computer in it
  local there = { ["//tmp/x.txt"] = tonumber("100644", 8) }
  local cut, ran_cut = kinds("url://tmp/x.txt", nil, "wsl", there)
  eq(cut, "computer", "wsl: url: in front asks about the computer, also when the rest is there")
  eq(ran_cut, 0, "wsl: not opened on no")
  local bare, ran_bare = kinds("//tmp/x.txt", nil, "wsl", there)
  eq(bare, "", "wsl: without url: a file that is there is a path of Linux")
  eq(ran_bare, 1, "wsl: and it is opened")

  -- `url:` in front of a `file:` address
  local asked = kinds("url:file:///C:/lib-none/x.exe")
  eq(asked, "program", "url:file: a program")
  asked = kinds("url:file://lib-far/share/x.exe")
  eq(asked, "computer", "url:file: another computer")

  -- a blank or quote at the end of a `file:` address does not hide the extension
  for _, target in ipairs({
    [[url:file:///C:/lib-none/x.exe"]],
    [[file:///C:/lib-none/x.exe' ]],
    [[url:file:///C:/lib-none/x.bat" ']],
  }) do
    local said, ran_on_no = kinds(target)
    eq(said, "program", "asked despite the end: " .. target)
    eq(ran_on_no, 0, "nothing opened on no: " .. target)
  end

  -- what is opened after the yes is the caller's own text: nothing is handed back to `open`
  local _, opened, arguments, question = kinds([[url:C:\lib-none\x.exe]], { true })
  eq(opened, 1, "opened after the yes")
  eq(arguments, 0, "open gets no rewritten target")
  ok(
    question:find([[C:\lib-none\x.exe]], 1, true) and not question:find("url:", 1, true),
    "the question names the path"
  )

  -- outside Windows "url:run" is a file name, and one with the right to execute is asked about under it
  local executable, plain = tonumber("100755", 8), tonumber("100644", 8)
  local cwd_file = "url:run"
  local ran, on_no, _, named = kinds(cwd_file, nil, "other", { [cwd_file] = executable })
  eq(ran, "program", "other: a file called url:run is asked about")
  eq(on_no, 0, "other: not opened on no")
  ok(named:find("url:run", 1, true), "other: under its own name: " .. named)
  local shown, at_once = kinds("url:notes", nil, "other", { ["url:notes"] = plain })
  eq(shown, "", "other: a plain file of such a name is shown")
  eq(at_once, 1, "other: and opened")
  local none = kinds("url:/lib-none/x.sh", nil, "other", { ["/lib-none/x.sh"] = executable })
  eq(none, "program", "other: nothing of the whole name is there, so the rest is judged")
end
