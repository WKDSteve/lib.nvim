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
      press("<CR>")
      eq(started, 0, "<CR> is no")

      eq(ask_program(path, open), nil)
      vim.wait(require("lib.nvim.ui.kit.confirm").ASK_HOTKEY_GRACE_MS + 50)
      press("y")
      eq(started, 1, "yes")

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
  vim.fn.delete(dir, "rf")
  if not done then
    error(err, 0)
  end
end
