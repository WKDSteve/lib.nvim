-- Test sheet (testing.nvim, docs/SHEETS.md): `copy_to_clipboard(text, on_done)` without a clipboard provider, through
-- the real xclip into the selection of a display of its own (Xvfb). xclip leaves a process behind that serves the
-- selection, which a stand-in does not: the callback must not wait for it, and it must outlive the editor.
-- The clipboard of the session is never touched: DISPLAY names the Xvfb of the sheet, WAYLAND_DISPLAY is empty.
-- The server ends with the sheet, after two minutes at the latest (`timeout`).

return {
  id = "lib.copy-to-clipboard-x11",
  title = "copy_to_clipboard with a callback through the real xclip, on a display of its own",
  minit = "TESTS/sheets/minit.lua",
  requires = {
    {
      lua = "vim.fn.has('linux') == 1 and vim.fn.has('wsl') == 0",
      reason = "xclip and Xvfb are programs of Linux",
    },
    {
      lua = "vim.fn.executable('Xvfb') == 1 and vim.fn.executable('xclip') == 1 and vim.fn.executable('timeout') == 1",
      reason = "Xvfb, xclip or timeout is not installed",
    },
  },
  steps = {
    {
      lua = [[
      vim.env.DISPLAY, vim.env.WAYLAND_DISPLAY = "", ""
      _G.number = ""
      local server = vim.system(
        { "timeout", "120", "Xvfb", "-displayfd", "1", "-screen", "0", "64x64x24", "-nolisten", "tcp" },
        { stderr = false, stdout = function(_, data) _G.number = _G.number .. (data or "") end }
      )
      _G.pid = server.pid]],
      note = "an X server of its own",
    },
    { wait = "_G.number:find('^%d+\\n') ~= nil", timeout = 20000, note = "it has a display" },
    {
      lua = [[
      _G.display = ":" .. _G.number:match("^%d+")
      vim.env.DISPLAY = _G.display
      _G.selection = function()
        -- (an empty variable reads as nil)
        assert((vim.env.WAYLAND_DISPLAY or "") == "" and vim.env.DISPLAY == _G.display)
        return vim.system({ "xclip", "-o", "-selection", "clipboard" }, { timeout = 5000 }):wait().stdout
      end
      vim.g.loaded_clipboard_provider = 1 -- anything but 2: no provider
      assert(vim.fn.has("clipboard") == 0, "there is still a provider")
      _G.copy = require("lib.nvim.cross.copy_to_clipboard")
      _G.text = "Äpfel, Öl & Straße 日本\n\nletzte Zeile\n"
      _G.copy(_G.text, function(ok) _G.first = ok end)]],
      note = "no provider, a copy with a callback",
    },
    {
      wait = "_G.first == true",
      timeout = 5000,
      note = "true, although xclip's process lives on",
    },
    { expect = "_G.selection() == _G.text", note = "the selection holds the text unchanged" },
    {
      lua = "_G.copy('one', function() end) _G.copy('two', function(ok) _G.second = ok end)",
      note = "two copies in a row",
    },
    { wait = "_G.second == true", timeout = 5000 },
    { expect = "_G.selection() == 'two'", note = "the last one wins" },
    {
      -- An editor of its own, not a `restart`: that ends every process the old editor left behind, xclip's too.
      lua = [[
      local code = "vim.g.loaded_clipboard_provider = 1 "
        .. "local copy = require('lib.nvim.cross.copy_to_clipboard') "
        .. "copy('replaced', function() end) copy('kept über :qa', function() end)"
      _G.quit = vim.system({
        vim.v.progpath, "-n", "-i", "NONE", "--headless", "-u", "NONE",
        "--cmd", "set rtp^=" .. vim.fn.fnameescape(vim.fn.getcwd()), "-c", "lua " .. code, "-c", "qa",
      }, { timeout = 20000, stdout = false, stderr = false }):wait().code]],
      timeout = 25000,
      note = "another editor copies twice and quits at once",
    },
    { expect = "_G.quit == 0", note = "it is gone" },
    { expect = "_G.selection() == 'kept über :qa'", note = "the text is there without it" },
    { lua = "vim.uv.kill(_G.pid, 'sigterm')", note = "the server ends" },
  },
}
