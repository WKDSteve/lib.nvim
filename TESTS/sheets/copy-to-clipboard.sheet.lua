-- Test sheet (testing.nvim, docs/SHEETS.md): `copy_to_clipboard(text, on_done)` in an editor without a clipboard
-- provider, where an external tool has to take the text. copy_to_clipboard_async_spec.lua pins the order of the calls
-- with a stand-in for `vim.system`; here real processes run in a real event loop, and the editor really quits.
-- The tools are scripts first on the child's PATH that take 1.5 s and write what they get into a file: no clipboard
-- of the machine is touched. copy-to-clipboard-x11.sheet.lua does the same with the real xclip.
local HELPERS = [[
_G.dir = vim.fs.normalize(vim.fn.stdpath("cache")) .. "/fake-clipboard"
_G.read = function(name)
  local f = io.open(_G.dir .. "/" .. name, "rb")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end
]]

return {
  id = "lib.copy-to-clipboard",
  title = "copy_to_clipboard with a callback, no provider: no freeze, the last copy wins, :qa loses nothing",
  minit = "TESTS/sheets/minit.lua",
  requires = {
    {
      lua = "vim.fn.has('win32') == 0 and vim.fn.has('wsl') == 0",
      reason = "the stand-ins are shell scripts for the tools of Linux and macOS",
    },
  },
  steps = {
    {
      lua = HELPERS
        .. [[
      vim.fn.mkdir(_G.dir, "p")
      local script = {
        "#!/bin/sh",
        "cat > '" .. _G.dir .. "/part'",
        "sleep 1.5",
        "mv '" .. _G.dir .. "/part' '" .. _G.dir .. "/clipboard'",
        "echo run >> '" .. _G.dir .. "/runs'",
      }
      for _, tool in ipairs({ "wl-copy", "xclip", "xsel", "pbcopy" }) do
        vim.fn.writefile(script, _G.dir .. "/" .. tool)
        assert(vim.uv.fs_chmod(_G.dir .. "/" .. tool, 493)) -- 0755
      end
      vim.env.PATH = _G.dir .. ":" .. vim.env.PATH
      vim.env.DISPLAY, vim.env.WAYLAND_DISPLAY = "", ""
      vim.g.loaded_clipboard_provider = 1 -- anything but 2: no provider
      assert(vim.fn.has("clipboard") == 0, "there is still a provider")
      assert(vim.startswith(vim.fn.exepath("wl-copy"), _G.dir), "the stand-in is not the first on the PATH")
      _G.copy = require("lib.nvim.cross.copy_to_clipboard")
      _G.answers = {}
      _G.answer = function(name)
        return function(ok) _G.answers[#_G.answers + 1] = name .. "=" .. tostring(ok) end
      end]],
      note = "no provider; the clipboard tools are slow stand-ins",
    },

    -- the editor goes on while the tool works
    {
      lua = [[
      _G.gap, _G.ticks = 0, 0
      local last = vim.uv.hrtime()
      _G.timer = assert(vim.uv.new_timer())
      _G.timer:start(0, 10, vim.schedule_wrap(function()
        local now = vim.uv.hrtime()
        _G.gap, _G.ticks, last = math.max(_G.gap, (now - last) / 1e6), _G.ticks + 1, now
      end))
      _G.text = "Äpfel, Öl & Straße 日本 🙂\n\n\t$(echo no) `x` 'y' \"z\"\nletzte Zeile\n"
      _G.copy(_G.text, _G.answer("text"))]],
      note = "a copy with a callback; a timer watches for a standstill",
    },
    { input = "ityped<Esc>", note = "typing while the tool runs" },
    {
      wait = "vim.api.nvim_get_current_line() == 'typed'",
      timeout = 1000,
      note = "is not held up",
    },
    { expect = "#_G.answers == 0", note = "the tool is still at work" },
    { wait = "#_G.answers > 0", timeout = 15000 },
    { expect = "_G.answers[1] == 'text=true'", note = "the callback gets true" },
    {
      expect = "_G.ticks > 20 and _G.gap < 1000",
      note = "the editor never stood still for as long as the tool took",
    },
    { lua = "_G.timer:close()" },
    {
      expect = "_G.read('clipboard') == _G.text",
      note = "umlauts, wide characters, line breaks and shell characters arrive byte for byte",
    },

    -- two copies in a row
    {
      lua = "_G.answers = {} _G.copy('first', _G.answer('first')) _G.copy('second', _G.answer('second'))",
      note = "two copies in a row",
    },
    { wait = "#_G.answers == 2", timeout = 20000 },
    {
      expect = "table.concat(_G.answers, ' ') == 'first=true second=true'",
      note = "both are answered",
    },
    { expect = "_G.read('clipboard') == 'second'", note = "the last one is on the clipboard" },

    -- a copy, and the editor quits at once
    {
      lua = "os.remove(_G.dir .. '/clipboard') _G.copy('kept über :qa\\n', function() end)",
      note = "a copy ...",
    },
    { restart = true, note = "... and :qa! at once" },
    { lua = HELPERS },
    {
      expect = "_G.read('clipboard') == 'kept über :qa\\n'",
      note = "the text is there after the editor has gone",
    },
  },
  manual = {
    "On Windows or WSL without a provider: a copy with a callback (gopath's gY), then paste elsewhere",
  },
}
