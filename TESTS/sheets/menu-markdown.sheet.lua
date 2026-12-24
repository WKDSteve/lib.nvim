-- Test sheet (testing.nvim, docs/SHEETS.md): a real right click in a markdown buffer opens the menu with
-- markdown.nvim's fly-out "Markdown": folds on a heading, checkbox entries on a checkbox line, the entries of the
-- document on both, with icons and rows that line up.
return {
  id = "lib.menu-markdown",
  title = "Right click on a heading and on a checkbox: Markdown with the entries of that line",
  minit = "TESTS/sheets/minit.lua",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    {
      lua = "_G.sheet_plugins('ui.nvim', 'markdown.nvim')",
      reason = "ui.nvim or markdown.nvim is not here",
    },
  },
  steps = {
    {
      lua = [[
      dofile("TESTS/sheets/_menu.lua")
      -- mdview.nvim and images.nvim as far as markdown.nvim asks for them: their two entries are shown
      vim.api.nvim_create_user_command("MDView", function() end, { nargs = "*" })
      package.preload["images"] = function() return { paste = function() end } end
      require("markdown").setup({})
      local file = vim.fs.normalize(vim.fn.tempname()) .. ".md"
      vim.fn.writefile({ "# A title", "", "## Section", "", "- [ ] a task", "", "plain text" }, file)
      vim.cmd.edit(vim.fn.fnameescape(file))
      vim.bo.filetype = "markdown"
      _G.document = { "Insert / Refresh TOC", "Sync References", "Preview in mdview", "Paste image" }
      _G.folds = { "Fold / Unfold Heading", "Fold below H2 (toggle)", "Unfold All" }
      _G.boxes = { "Cycle Checkbox", "Checkbox: Open", "Checkbox: Done", "Checkbox: Cancelled" }
      _G.none_of = function(labels)
        return #vim.tbl_filter(_G.has, labels) == 0
      end]],
      note = "a markdown file with a heading and a checkbox",
    },

    { lua = "_G.right_click('Section')", note = "a right click on the heading" },
    { wait = "_G.has('Markdown')", timeout = 5000, note = "the menu has Markdown" },
    { lua = "_G.check({ 'Markdown' })", note = "with an icon, all rows even" },
    { lua = "_G.pick('Markdown')" },
    { wait = "_G.has('Sync References')", timeout = 5000, note = "a click opens its entries" },
    {
      lua = "_G.check(vim.list_extend(vim.list_extend({}, _G.folds), _G.document))",
      note = "folds and document, each with an icon, the labels in one column",
    },
    { expect = "_G.none_of(_G.boxes)", note = "nothing about checkboxes" },
    { input = "<Esc>" },
    { wait = "not _G.menu_open()", timeout = 5000 },

    { lua = "_G.right_click('a task')", note = "a right click on the checkbox line" },
    { wait = "_G.has('Markdown')", timeout = 5000 },
    { lua = "_G.pick('Markdown')" },
    { wait = "_G.has('Sync References')", timeout = 5000 },
    {
      lua = "_G.check(vim.list_extend(vim.list_extend({}, _G.boxes), _G.document))",
      note = "checkbox and document, each with an icon, the labels in one column",
    },
    { expect = "_G.none_of(_G.folds)", note = "nothing about folds" },
    { lua = "_G.pick('Checkbox: Done')", note = "Done" },
    {
      wait = "not _G.menu_open() and vim.fn.getline(5) == '- [x] a task'",
      timeout = 5000,
      note = "ticks the box that was clicked",
    },
  },
}
