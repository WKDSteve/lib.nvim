-- TESTS/fs_ask_program_spec.lua -- fs.open.ask_program: a file the system would run is asked about, with its full path,
-- and nothing starts without a yes. The real dialog is used; the list of user interfaces is replaced.

return function(H)
  local eq, ok = H.eq, H.ok
  local ask_program = require("lib.nvim.fs.open.ask_program")
  local dir = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/ask_program"
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ "x" }, dir .. "/tool.exe")
  vim.fn.writefile({ "x" }, dir .. "/notes.txt")

  local started, uis = 0, { {} }
  local function open()
    started = started + 1
    return true
  end
  local function press(key)
    vim.api.nvim_feedkeys(vim.keycode(key), "xt", false)
    vim.wait(30)
  end
  -- a question nobody asked for takes no answer in its first moment
  local function answerable()
    vim.wait(require("lib.nvim.ui.kit.confirm").ASK_HOTKEY_GRACE_MS + 50)
  end

  local done, err = pcall(function()
    H.with_patched(vim.api, "nvim_list_uis", function()
      return uis
    end, function()
      eq(ask_program(dir .. "/notes.txt", open), true, "a text file is opened")
      eq(ask_program("https://example.com/a.exe", open), true, "a web address is opened")
      eq(started, 2, "at once")

      started = 0
      local path = dir .. "/tool.exe"
      eq(ask_program(path, open), nil, "a program: the question is open")
      local shown = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):gsub("%s+", "")
      ok(shown:find((path:gsub("%s+", "")), 1, true), "it shows the full path")
      press("y")
      eq(started, 0, "a key typed ahead is no answer")
      answerable()
      press("<CR>")
      eq(started, 0, "<CR> is no")
      -- the moment without answers was seen above; the later questions need only a short one
      local confirm = require("lib.nvim.ui.kit.confirm")
      local grace = confirm.ASK_HOTKEY_GRACE_MS
      confirm.ASK_HOTKEY_GRACE_MS = 20
      H.after_spec(function()
        confirm.ASK_HOTKEY_GRACE_MS = grace
      end)

      eq(ask_program(path, open), nil)
      answerable()
      press("y")
      eq(started, 1, "yes")

      -- what the composer hands on for a name like `$NAME`: the file that is asked about is the one meant
      if vim.fn.has("win32") == 0 then
        local validate = require("lib.nvim.bindings.usercmd.composer.argtypes").get("FILE").validate
        local function question(typed)
          local _, value = validate(typed)
          eq(ask_program(value, open), nil, "asked: " .. typed)
          local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), ""):gsub("%s+", "")
          answerable()
          press("<CR>")
          return text
        end
        vim.env.LIB_ASK_PROGRAM = "val"
        for _, name in ipairs({ "$LIB_ASK_PROGRAM", "val" }) do
          vim.fn.mkdir(dir .. "/" .. name, "p")
        end
        vim.fn.writefile({ "x" }, dir .. "/$LIB_ASK_PROGRAM/a.exe")
        vim.fn.writefile({ "x" }, dir .. "/val/a.exe")
        vim.fn.writefile({ "x" }, dir .. "/val/b.exe")
        assert(vim.uv.fs_symlink(dir .. "/val/b.exe", dir .. "/$LIB_ASK_PROGRAM/b.exe"))

        local text = question(dir .. "/$LIB_ASK_PROGRAM/a.exe")
        ok(text:find("/$LIB_ASK_PROGRAM/a.exe", 1, true), "the file as it is named")
        ok(not text:find("whichis", 1, true), "it is no link")
        text = question(dir .. "/$LIB_ASK_PROGRAM/b.exe")
        ok(text:find("whichis", 1, true), "a link says so")
        ok(text:find("/val/b.exe", 1, true), "and what it leads to")
        local cwd = vim.uv.cwd()
        vim.uv.chdir(dir)
        local went, why_not = pcall(function()
          text = question("./$LIB_ASK_PROGRAM/a.exe")
          ok(text:find("$LIB_ASK_PROGRAM/a.exe", 1, true), "a candidate of the working directory")
          ok(not text:find("whichis", 1, true), "it is no link either")
        end)
        vim.uv.chdir(cwd)
        assert(went, why_not)
      end

      started, uis = 0, {}
      local why
      eq(
        ask_program(path, open, function(message)
          why = message
        end),
        false,
        "nobody to ask"
      )
      eq(started, 0, "nothing is started")
      ok(why and why:find("tool.exe", 1, true), "and it is said")
    end)
  end)
  vim.env.LIB_ASK_PROGRAM = nil
  vim.fn.delete(dir, "rf")
  if not done then
    error(err, 0)
  end
end
