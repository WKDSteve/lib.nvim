-- TESTS/keymap_modifier_restore_spec.lua -- lib.nvim.bindings.keymap.modifier gives a user's key back.

return function(H)
  local eq = H.eq
  local modifier = require("lib.nvim.bindings.keymap.modifier")

  modifier.teardown()
  vim.keymap.set("n", "\\", "<Cmd>echo 'mine'<CR>", { desc = "my backslash" })

  local ran, err = pcall(function()
    modifier.setup({ experimental = true })
    modifier.setup({ experimental = true })
    modifier.teardown()
    eq(vim.fn.maparg("\\", "n"), "<Cmd>echo 'mine'<CR>", "teardown: the user's mapping is back")

    -- a key mapped anew after setup belongs to the user
    modifier.setup({ experimental = true })
    vim.keymap.set("n", "\\", "<Cmd>echo 'later'<CR>")
    modifier.teardown()
    eq(vim.fn.maparg("\\", "n"), "<Cmd>echo 'later'<CR>", "teardown: a newer mapping stays")
  end)

  modifier.teardown()
  pcall(vim.keymap.del, "n", "\\")
  assert(ran, err)
end
