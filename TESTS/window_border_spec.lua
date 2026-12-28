-- TESTS/window_border_spec.lua -- the default border of a plugin gives way to 'winborder'.
return function(H)
  local ok, eq = H.ok, H.eq
  local border = require("lib.nvim.window").border

  ---The corner Neovim draws for a float opened with this default.
  local function corner(default)
    local buf = vim.api.nvim_create_buf(false, true)
    local win = vim.api.nvim_open_win(buf, false, {
      relative = "editor",
      row = 1,
      col = 1,
      width = 10,
      height = 1,
      title = "x",
      border = border(default),
    })
    local drawn = vim.api.nvim_win_get_config(win).border
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_buf_delete(buf, { force = true })
    return type(drawn) == "table" and drawn[1] or drawn
  end

  if vim.fn.exists("&winborder") == 0 then
    eq(border("rounded"), "rounded", "without the option the default stands")
    print("n/a  'winborder' came with Neovim 0.11")
    return
  end

  local saved = vim.o.winborder
  vim.o.winborder = ""
  eq(corner("rounded"), "╭", "the option not set: the default of the plugin")
  vim.o.winborder = "double"
  eq(corner("rounded"), "╔", "the option set: that border")
  vim.o.winborder = "none"
  ok(corner("rounded") ~= "╭", "none is an answer, too, also for a window with a title")

  -- A scratch float without a border of its own follows, too; its footer needs a frame to sit in.
  local function scratch(opts)
    local win =
      require("lib.nvim.window.make_scratch")(vim.tbl_extend("force", { lines = { "text" } }, opts))
    local config = vim.api.nvim_win_get_config(win)
    vim.api.nvim_win_close(win, true)
    return type(config.border) == "table" and config.border[1] or config.border, config.footer
  end
  vim.o.winborder = "double"
  local drawn, footer = scratch({ footer = "keys" })
  eq(drawn, "╔", "make_scratch: the option set")
  ok(footer ~= nil, "make_scratch: the footer is in the frame of the option")
  eq((scratch({ border = "single" })), "┌", "make_scratch: a border the caller asked for stays")
  vim.o.winborder = "none"
  drawn, footer = scratch({ footer = "keys" })
  ok(drawn ~= "╭", "make_scratch: none is an answer")
  eq(footer, nil, "make_scratch: without a frame no footer")
  vim.o.winborder = ""
  eq((scratch({})), "╭", "make_scratch: the option not set")
  vim.o.winborder = saved
end
