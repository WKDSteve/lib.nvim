-- Test sheet (testing.nvim, docs/SHEETS.md): a real right click on a path opens the menu with gopath.nvim's fly-out
-- "Paths": its entries, their icons, and rows that line up. A file that does not exist cannot be revealed.
return {
  id = "lib.menu-paths",
  title = "Right click on a path: Paths with its entries, icons and even rows",
  minit = "TESTS/sheets/minit.lua",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    {
      lua = "_G.sheet_plugins('ui.nvim', 'gopath.nvim')",
      reason = "ui.nvim or gopath.nvim is not here",
    },
  },
  steps = {
    {
      lua = [[
      dofile("TESTS/sheets/_menu.lua")
      require("gopath").setup({ deps_popup = false })
      _G.dir = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(_G.dir, "p")
      vim.fn.writefile({ "the target" }, _G.dir .. "/target.txt")
      vim.fn.writefile({ "a file", "see ./target.txt there", "", "see ./missing.txt there" }, _G.dir .. "/start.txt")
      vim.cmd.edit(vim.fn.fnameescape(_G.dir .. "/start.txt"))]],
      note = "a file that names another one",
    },
    { lua = "_G.right_click('target')", note = "a right click on the path" },
    { wait = "_G.has('Paths')", timeout = 5000, note = "the menu has Paths" },
    { lua = "_G.check({ 'Paths' })", note = "with an icon, all rows even" },
    { lua = "_G.pick('Paths')", note = "a click on it" },
    { wait = "_G.has('Open')", timeout = 5000, note = "opens its entries" },
    {
      lua = "_G.check({ 'Open', 'Reveal in File Manager', 'Reveal in filetree.nvim' })",
      note = "each with an icon, the labels in one column",
    },
    { lua = "_G.pick('Open')", note = "Open" },
    {
      wait = "not _G.menu_open() and vim.api.nvim_get_current_line() == 'the target'",
      timeout = 5000,
      note = "opens the file the click was on",
    },
    { lua = "vim.cmd.edit(vim.fn.fnameescape(_G.dir .. '/start.txt')) _G.right_click('missing')" },
    {
      wait = "_G.has('Paths')",
      timeout = 5000,
      note = "a right click on a file that is not there",
    },
    { lua = "_G.pick('Paths')" },
    {
      wait = "_G.has('Open')",
      timeout = 5000,
      note = "can be opened (gopath offers to create it)",
    },
    {
      expect = "not _G.has('Reveal in File Manager') and not _G.has('Reveal in filetree.nvim')",
      note = "but not be shown anywhere",
    },
  },
}
