-- TESTS/fs_ask_program_address_path_spec.lua -- an address is not looked at as a path on Windows and WSL: there a look
-- at "file:///C:/x/calc.exe#/../../README.md" finds a README. That is played here; nothing is started or looked for.

return function(H)
  local eq = H.eq
  local ask_program = require("lib.nvim.fs.open.ask_program")
  local uv = vim.uv or vim.loop

  ---@return string question  "" when none
  ---@return integer opened
  ---@return string looked  what was looked at
  local function run(target, system, opts)
    local question, opened, looked = "", 0, {}
    local dialog = package.loaded["lib.nvim.ui.dialog"]
    package.loaded["lib.nvim.ui.dialog"] = {
      yesno = function(text, _, cb)
        question = text
        cb(false)
      end,
    }
    local real_stat = uv.fs_stat
    local done, failure = pcall(function()
      H.with_patched(vim.api, "nvim_list_uis", function()
        return { {} }
      end, function()
        H.with_patched(uv, "fs_stat", function(path, ...)
          if type(path) == "string" and path:find("README%.md[\"']?$") then
            looked[#looked + 1] = path
            return { type = "file", mode = tonumber("100644", 8) }
          end
          return real_stat(path, ...)
        end, function()
          ask_program(target, function()
            opened = opened + 1
            return true
          end, nil, vim.tbl_extend("force", { system = system, own = {} }, opts or {}))
        end)
      end)
    end)
    package.loaded["lib.nvim.ui.dialog"] = dialog
    if not done then
      error(failure, 0)
    end
    return question, opened, table.concat(looked, "\n")
  end

  local tail = "/../../../../README.md"
  for _, system in ipairs({ "windows", "wsl" }) do
    for _, target in ipairs({
      "file:///C:/lib-none/calc.exe#" .. tail,
      "file:///C:/lib-none/calc.exe?" .. tail,
      "file:/C:/lib-none/calc.exe#" .. tail,
      "url:file:///C:/lib-none/calc.exe#" .. tail,
      "FILE:///C:/lib-none/calc.exe#" .. tail,
    }) do
      local question, opened = run(target, system)
      H.ok(question ~= "", system .. " asked: " .. target)
      eq(opened, 0, system .. " not opened on no: " .. target)
    end

    -- another computer is asked about, also where only that is asked
    for _, opts in ipairs({ {}, { computer_only = true } }) do
      local question, opened = run("file://lib-far/share/x.exe#" .. tail, system, opts)
      H.ok(question:find("another computer", 1, true), system .. " computer: " .. question)
      eq(opened, 0, system .. " computer: not opened")
    end

    -- the other addresses are handed on as before, without a look at them
    for _, target in ipairs({
      "ftp://lib-none/x.exe#" .. tail,
      "own:thing" .. tail,
      "url:ftp://lib-none/x" .. tail,
    }) do
      local _, _, looked = run(target, system)
      eq(looked, "", system .. " no look: " .. target)
    end

    local question, opened, looked = run("C:/lib-none/README.md", system)
    eq(question, "", system .. " a path: no question")
    eq(opened, 1, system .. " a path: opened")
    H.ok(looked ~= "", system .. " a path is looked at")
  end

  -- a `file:` address with something in front of it that only a handler may take off is asked about
  local bom, nbsp = "\239\187\191", "\194\160"
  for _, system in ipairs({ "windows", "wsl" }) do
    for _, front in ipairs({ '"', "'", "<", bom, nbsp, '"url:', "url:" .. bom, "<url:<" }) do
      for _, opts in ipairs({ {}, { computer_only = true } }) do
        local target = front .. "file:///C:/lib-none/calc.exe"
        local question, opened = run(target, system, opts)
        H.ok(question ~= "", system .. " asked: " .. target)
        eq(opened, 0, system .. " not opened on no: " .. target)
      end
    end
  end
  -- the same in front of `url:` alone: what is behind it may be a program or a share
  for _, system in ipairs({ "windows", "wsl" }) do
    for _, target in ipairs({
      '"url:calc',
      '"url:\\\\lib-far\\x',
      "<url:calc",
      bom .. "url:calc",
      "url:<url:calc",
    }) do
      local question, opened = run(target, system)
      H.ok(
        question:find("not clear", 1, true),
        system .. " asked as unclear: " .. target .. " " .. question
      )
      eq(opened, 0, system .. " not opened on no: " .. target)
    end
    eq(
      (run('"url:calc', system, { computer_only = true })),
      "",
      system .. " a browser runs nothing"
    )
  end
  eq((run('"url:calc', "other")), "", "other: a name like any other")
  -- other signs in front, and several of them; a web address behind them is not written in full
  local guillemet = "\194\171"
  for _, front in ipairs({ "'", guillemet, "\"'" .. guillemet .. " <( " }) do
    local question, opened = run(front .. "url:calc", "windows")
    H.ok(
      question:find("not clear", 1, true),
      "asked as unclear behind " .. front .. ": " .. question
    )
    eq(opened, 0, "not opened on no behind " .. front)
    for _, system in ipairs({ "windows", "wsl" }) do
      local web = front .. "https://example.com/a.exe" .. front
      local asked, ran = run(web, system)
      H.ok(asked:find("not clear", 1, true), system .. " a web address behind them: " .. web)
      eq(ran, 0, system .. " and is not opened on no: " .. web)
    end
  end

  local question = run('"file:///C:/lib-none/calc.exe', "other")
  H.ok(not question:find("not clear", 1, true), "other: a quote is part of a name: " .. question)

  -- elsewhere a `..` leads through folders that are there, and a file may have any name
  local _, _, looked = run("own:thing/README.md", "other")
  H.ok(looked ~= "", "other: looked at as a path")
end
