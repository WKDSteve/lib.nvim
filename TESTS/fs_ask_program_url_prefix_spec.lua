-- TESTS/fs_ask_program_url_prefix_spec.lua -- fs.open.ask_program: `url:` in front of a path is no way around the two
-- questions, since the handler of Windows takes it off and opens the rest. The disk and the dialog are replaced,
-- nothing is opened.

return function(H)
  local eq, ok = H.eq, H.ok
  local ask_program = require("lib.nvim.fs.open.ask_program")
  local foreign_host = require("lib.nvim.fs.foreign_host")

  ---@return string kinds  "computer", "program", as they were asked, answered with no at the end
  ---@return integer opened
  local function kinds(target, answers)
    local asked, opened, looks = {}, 0, {}
    local real_stat = vim.uv.fs_stat
    H.with_patched(vim.api, "nvim_list_uis", function()
      return { {} }
    end, function()
      H.with_patched(vim.uv, "fs_stat", function(path, ...)
        if type(path) == "string" and foreign_host(path) then
          looks[#looks + 1] = path
          return nil
        end
        return real_stat(path, ...)
      end, function()
        H.with_patched(require("lib.nvim.ui.dialog"), "yesno", function(text, _, answer)
          asked[#asked + 1] = { text = text, answer = answer }
        end, function()
          ask_program(target, function()
            opened = opened + 1
            return true
          end, nil, { system = "windows", own = {} })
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
    return table.concat(out, " "), opened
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
end
