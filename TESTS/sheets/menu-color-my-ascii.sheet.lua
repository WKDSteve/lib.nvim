-- Test sheet (testing.nvim, docs/SHEETS.md): a real right click in a fenced block of a markdown buffer opens the menu
-- with color_my_ascii.nvim's fly-out: its entries, their icons, and rows that line up. The rows are drawn here, the
-- entries come from color_my_ascii.nvim, ui.nvim puts them together.
return {
  id = "lib.menu-color-my-ascii",
  title = "Right click in a code block: Color My ASCII with its entries, icons and even rows",
  minit = "TESTS/sheets/minit.lua",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    {
      lua = "_G.sheet_plugins('ui.nvim', 'color_my_ascii.nvim')",
      reason = "ui.nvim or color_my_ascii.nvim is not here",
    },
  },
  steps = {
    {
      lua = [[
      dofile("TESTS/sheets/_menu.lua")
      require("color_my_ascii").setup({})
      vim.api.nvim_buf_set_lines(0, 0, -1, false, {
        "# A title", "", "plain text", "", "```ascii", "+------+", "| boxed |", "+------+", "```",
      })
      vim.bo.filetype = "markdown"]],
      note = "a markdown buffer with a code block",
    },
    { lua = "_G.right_click('boxed')", note = "a right click in the block" },
    { wait = "_G.has('Color My ASCII')", timeout = 5000, note = "the menu has Color My ASCII" },
    { lua = "_G.check({ 'Color My ASCII' })", note = "with an icon, all rows even" },
    { lua = "_G.pick('Color My ASCII')", note = "a click on it" },
    { wait = "_G.has('Toggle ASCII highlighting')", timeout = 5000, note = "opens its entries" },
    {
      lua = [[_G.check({
        "Toggle ASCII highlighting", "Switch color scheme", "Highlight info for character under cursor",
        "Yank fence content", "Open fence in split", "Run fence content",
        "Format fence", "Straighten box-drawing edges (align)", "Unwrap fence under cursor",
        "Wrap line in a fence",
      })]],
      note = "all ten, each with an icon, the labels in one column",
    },
    { lua = "_G.pick('Unwrap fence under cursor')", note = "one is run" },
    {
      wait = "not _G.menu_open() and not vim.tbl_contains(vim.api.nvim_buf_get_lines(0, 0, -1, false), '```ascii')",
      timeout = 5000,
      note = "it works on the block that was clicked",
    },

    { lua = "_G.right_click('plain')", note = "a right click outside a block" },
    { wait = "_G.has('Color My ASCII')", timeout = 5000 },
    { lua = "_G.pick('Color My ASCII')" },
    {
      wait = "_G.has('Wrap line in a fence')",
      timeout = 5000,
      note = "a line can be wrapped there",
    },
    { expect = "not _G.has('Yank fence content')", note = "there is no block to yank" },
  },
  manual = {
    "In your terminal and font: the icons are pictures, not boxes, and none is cut off or overlaps its label",
  },
}
