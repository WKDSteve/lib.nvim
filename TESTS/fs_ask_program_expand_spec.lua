-- TESTS/fs_ask_program_expand_spec.lua -- what Windows makes another name of (`%NAME%`, a name without an extension
-- behind `url:`) is asked about before it is handed on. Nothing is started: dialog and opener are stand-ins.

return function(H)
  local eq = H.eq
  local ask_program = require("lib.nvim.fs.open.ask_program")

  ---@return string question  "" when none
  ---@return integer opened
  local function run(target, yes, system, opts)
    local question, opened = "", 0
    local dialog = package.loaded["lib.nvim.ui.dialog"]
    package.loaded["lib.nvim.ui.dialog"] = {
      yesno = function(text, _, cb)
        question = text
        cb(yes or false)
      end,
    }
    local done, failure = pcall(function()
      H.with_patched(vim.api, "nvim_list_uis", function()
        return { {} }
      end, function()
        ask_program(target, function()
          opened = opened + 1
          return true
        end, nil, vim.tbl_extend(
          "force",
          { system = system or "windows", own = {} },
          opts or {}
        ))
      end)
    end)
    package.loaded["lib.nvim.ui.dialog"] = dialog
    if not done then
      error(failure, 0)
    end
    return question, opened
  end

  for _, target in ipairs({
    "%ComSpec%",
    "%LOGONSERVER%\\lib-none\\x.txt",
    "C:\\lib-none\\%x%\\notes.txt",
    "url:%ComSpec%",
    "url:calc",
    "url:calc.",
    "url:C:\\lib-none\\x",
  }) do
    for _, system in ipairs({ "windows", "wsl" }) do
      local question, opened = run(target, false, system)
      H.ok(question:find("not clear", 1, true), system .. " asked: " .. target .. ": " .. question)
      eq(opened, 0, system .. " not opened on no: " .. target)
      local _, after = run(target, true, system)
      eq(after, 1, system .. " opened on yes: " .. target)
    end
  end

  for _, target in ipairs({
    "url:C:\\lib-none\\notes.txt",
    "url:C:\\lib-none\\",
    "url:https://example.com/a%20b%20c",
    "https://example.com/%41%42",
    "C:\\lib-none\\x",
    "C:\\lib-none\\100%.txt",
  }) do
    local question, opened = run(target)
    eq(question, "", "not asked: " .. target)
    eq(opened, 1, "opened: " .. target)
  end

  -- outside Windows nothing expands a name, and a browser that is started itself shows what it gets
  for _, target in ipairs({ "%ComSpec%", "url:/lib-none/calc" }) do
    local question = run(target, false, "other")
    eq(question, "", "other: " .. target)
  end
  eq((run("url:calc", false, "windows", { computer_only = true })), "", "a browser: no question")
end
