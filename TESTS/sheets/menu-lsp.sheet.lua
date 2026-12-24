-- Test sheet (testing.nvim, docs/SHEETS.md): a real right click in a buffer with a language server opens the menu with
-- lsp.nvim's fly-out "LSP": its eight groups, their icons, and rows that line up. The server is a function in the
-- editor (`cmd`), nothing is installed or started.
return {
  id = "lib.menu-lsp",
  title = "Right click in an LSP buffer: the eight groups with icons and even rows, and one entry run",
  minit = "TESTS/sheets/minit.lua",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    {
      lua = "_G.sheet_plugins('ui.nvim', 'lsp.nvim')",
      reason = "ui.nvim or lsp.nvim is not here",
    },
  },
  steps = {
    {
      lua = [[
      dofile("TESTS/sheets/_menu.lua")
      -- trouble.nvim and fzf-lua as far as lsp.nvim asks for them: their entries are shown
      for _, name in ipairs({ "trouble", "fzf-lua" }) do
        package.preload[name] = function() return { setup = function() end } end
      end
      require("lsp").setup({})
      local dir = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(dir, "p")
      vim.fn.writefile({ "definition", "", "a use of it" }, dir .. "/file.txt")
      vim.cmd.edit(vim.fn.fnameescape(dir .. "/file.txt"))
      local uri = vim.uri_from_bufnr(0)
      local start = { line = 0, character = 0 }
      local answers = {
        initialize = { capabilities = { definitionProvider = true } },
        ["textDocument/definition"] = { uri = uri, range = { start = start, ["end"] = start } },
      }
      local id = 0
      vim.lsp.start({
        name = "stand-in",
        root_dir = dir,
        cmd = function(dispatchers)
          local closing = false
          local function stop()
            closing = true
            vim.schedule(function() dispatchers.on_exit(0, 0) end)
          end
          return {
            request = function(method, _, callback)
              id = id + 1
              vim.schedule(function() callback(nil, answers[method]) end)
              return true, id
            end,
            notify = function(method)
              if method == "exit" then stop() end
              return true
            end,
            is_closing = function() return closing end,
            terminate = stop,
          }
        end,
      })]],
      note = "a buffer with a language server",
    },
    { wait = "vim.lsp.get_clients({ bufnr = 0 })[1] ~= nil", timeout = 5000 },
    { lua = "_G.right_click('use')", note = "a right click" },
    { wait = "_G.has('LSP')", timeout = 5000, note = "the menu has LSP" },
    { lua = "_G.check({ 'LSP' })", note = "with an icon, all rows even" },
    { lua = "_G.pick('LSP')" },
    { wait = "_G.has('Navigation')", timeout = 5000, note = "a click opens the groups" },
    {
      lua = [[_G.check({
        "Navigation", "Rename", "Formatter", "Diagnostics", "Picker", "Trouble", "Toggles", "Workspace",
      })]],
      note = "all eight, each with an icon, the labels in one column",
    },
    { lua = "_G.pick('Navigation')" },
    { wait = "_G.has('Go to definition')", timeout = 5000, note = "a group opens its entries" },
    {
      lua = "_G.check({ 'Go to definition', 'Go to declaration', 'List references' })",
      note = "even rows here too, with the keys on the right",
    },
    { lua = "_G.pick('Go to definition')", note = "one is run" },
    {
      wait = "not _G.menu_open() and vim.api.nvim_get_current_line() == 'definition'",
      timeout = 5000,
      note = "the server's answer moves the cursor",
    },
  },
  manual = {
    "With the real trouble.nvim, fzf-lua and a language server: the entries of Trouble and Picker open their lists",
  },
}
