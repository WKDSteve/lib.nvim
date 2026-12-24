-- TESTS/ui_kit_sidebar_wiped_spec.lua -- a hidden sidebar whose buffer was wiped from outside is opened
-- anew by name, instead of `open` answering nil from then on.

return function(H)
  local eq, ok = H.eq, H.ok
  local api = vim.api
  local sidebar = require("lib.nvim.ui.kit.sidebar")

  vim.cmd("tabnew")
  local opts = { name = "zz_wiped", lines = { "one" }, size = 20 }
  local first = sidebar.open(opts)
  ok(first, "opens")
  ok(first:hide(), "hides")
  api.nvim_buf_delete(first.bufnr, { force = true })

  local second = sidebar.open(opts)
  ok(second, "opens again after its buffer was wiped")
  ok(second and second:is_visible(), "and is on screen")
  eq(api.nvim_buf_get_lines(second.bufnr, 0, -1, false)[1], "one", "with its content")
  eq(first:is_closed(), true, "the dead handle is closed")
  eq(#sidebar.list(), 1, "one sidebar is registered")

  sidebar.close_all()
  vim.cmd("tabclose")
end
