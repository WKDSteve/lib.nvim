-- TESTS/sheets/notify-chip-quiet.sheet.lua -- the notify chips of the UX live checklist (2026-09-29, T4-1, T4-2,
-- T5; task ALL/blaetter-fuer-die-ux-live-checkliste-8-bloecke) on the installed config, as a person sees them:
-- * T4-1: an INFO goes to a chip and nowhere else: not to :messages, not to the bottom line of the screen
-- * T5-2: a single-line message keeps the title "<source> <level>"
-- * T5-1: a multi-line error takes its first line as the chip's title, the rest is the body; :messages gets that first
--   line only (messages_min_level = ERROR, lib.nvim@4ba1750)
-- * T4-2: `:Lib notify last` and `:Lib notify history`, typed, show the whole text
-- `config = "user"` (the `:Lib` command and ui.nvim's chips come from the config): where there is none (CI) the sheet
-- is a skip. The config loads its own lib.nvim checkout: the sheet checks the code that checkout has.
local HELPERS = [[
_G.__floats = function()
  local out = {}
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local c = vim.api.nvim_win_get_config(w)
    if c.relative ~= '' then
      local title = ''
      if type(c.title) == 'table' then
        for _, chunk in ipairs(c.title) do title = title .. (chunk[1] or '') end
      elseif type(c.title) == 'string' then
        title = c.title
      end
      local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), '\n')
      out[#out + 1] = { title = title, text = text }
    end
  end
  return out
end
_G.__chip = function(title, body)
  for _, f in ipairs(_G.__floats()) do
    if f.title == title and f.text:find(body, 1, true) then return true end
  end
  return false
end
_G.__messages = function() return vim.api.nvim_exec2('messages', { output = true }).output end
_G.__bottom = function()
  local s = ''
  for c = 1, vim.o.columns do s = s .. vim.fn.screenstring(vim.o.lines, c) end
  return s
end
_G.__buftext = function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n') end
_G.__n = require('lib.nvim.notify').create('[sheet]', { popup = true, source = 'sheet.src' })
vim.cmd('messages clear')
]]

return {
  id = "lib.notify-chip-quiet",
  title = "Notify chips: quiet info, error title from the first line, the whole text in last and history",
  task = "ALL/blaetter-fuer-die-ux-live-checkliste-8-bloecke",
  config = "user",
  sizes = { { rows = 30, cols = 120 } },
  steps = {
    { wait = "package.loaded['lazy'] ~= nil", timeout = 60000, note = "lazy.nvim has started" },
    {
      wait = "require('lazy').stats().startuptime > 0",
      timeout = 60000,
      note = "lazy.nvim's start is done",
    },
    { steady = 2000, timeout = 60000, note = "VeryLazy and the deferred loads are over" },
    { lua = HELPERS, note = "a notifier with popups, an empty :messages" },

    -- T4-1, T5-2
    { lua = "_G.__n.notify('sheet info line', vim.log.levels.INFO)" },
    {
      wait = "_G.__chip('sheet.src info', 'sheet info line')",
      timeout = 5000,
      note = "T5-2: the info is a chip titled with the source and the level",
    },
    { steady = 500, timeout = 5000 },
    {
      expect = "not _G.__messages():find('sheet info line', 1, true)",
      note = "T4-1: the info is not in :messages",
    },
    {
      expect = "not _G.__bottom():find('sheet info line', 1, true)",
      note = "T4-1: and not echoed on the bottom line",
    },

    -- T5-1
    {
      lua = "_G.__n.notify('sheet: push failed' .. string.char(10) .. 'remote rejected the push', vim.log.levels.ERROR)",
    },
    {
      wait = "_G.__chip('[sheet] sheet: push failed', 'remote rejected the push')",
      timeout = 5000,
      note = "T5-1: the error's first line is the chip's title, the rest its body",
    },
    {
      expect = "_G.__messages():find('sheet: push failed', 1, true)"
        .. " and not _G.__messages():find('remote rejected', 1, true)",
      note = "T5-1: :messages has the error's first line only",
    },

    -- T4-2
    { keys = ":Lib notify last<CR>" },
    {
      wait = "_G.__buftext():find('sheet: push failed', 1, true) and _G.__buftext():find('remote rejected the push', 1, true)",
      timeout = 5000,
      note = "T4-2: :Lib notify last shows the whole last message",
    },
    { keys = "q" },
    { keys = ":Lib notify history<CR>" },
    {
      wait = "_G.__buftext():find('sheet info line', 1, true) and _G.__buftext():find('sheet: push failed', 1, true)",
      timeout = 5000,
      note = "T4-2: :Lib notify history holds both messages",
    },
  },
  manual = { "T4-3: whether messages = false everywhere is enough stays Stefan's decision" },
}
