-- TESTS/dev_registration_audit_spec.lua — lib.nvim.dev.registration_audit: what the files declare against what the
-- editor holds, for user commands, keymaps and diagnostic handlers.

return function(H)
  local eq, ok = H.eq, H.ok
  local audit = require("lib.nvim.dev.registration_audit")

  local root = vim.fn.tempname()
  vim.fn.mkdir(root .. "/lua", "p")
  vim.fn.writefile({
    'vim.api.nvim_create_user_command("RegHere", function() end, {})',
    "vim.api.nvim_create_user_command('RegGone', function() end, {})",
    "local name = 'x'",
    "vim.api.nvim_create_user_command(name, function() end, {})",
    'vim.api.nvim_buf_create_user_command(0, "RegBuf", function() end, {})',
    '-- vim.api.nvim_create_user_command("Comment", nil, {})',
    'vim.keymap.set({ "n", "x" }, "<leader>zz", function() end)',
    'vim.api.nvim_set_keymap("n", "<C-q>", "", {})',
    "vim.diagnostic.handlers.reg_handler = { show = function() end }",
    'vim.diagnostic.handlers["reg/other"] = {}',
  }, root .. "/lua/a.lua")

  local function keys(list)
    local out = {}
    for _, site in ipairs(list) do
      out[#out + 1] = site.key or "?"
    end
    return table.concat(out, " ")
  end

  eq(keys(audit.scan(root, "usercmd")), "RegHere RegGone ? RegBuf", "commands, a comment is none")
  eq(audit.scan(root, "usercmd")[2].line, 2, "with the line")
  eq(keys(audit.scan(root, "diagnostic")), "reg_handler reg/other", "handlers are assignments")

  -- A comma is part of a folder's name. `globpath` splits its first argument there and `glob_escape` leaves it as it
  -- is, so such a root has to be listed: `<base>/with` is the folder the split would have scanned instead.
  local base = vim.fn.tempname()
  for dir, cmd in pairs({ ["with,comma"] = "RegComma", with = "RegSplit" }) do
    vim.fn.mkdir(base .. "/" .. dir .. "/lua", "p")
    vim.fn.writefile(
      { ('vim.api.nvim_create_user_command("%s", f, {})'):format(cmd) },
      base .. "/" .. dir .. "/lua/a.lua"
    )
  end
  eq(keys(audit.scan(base .. "/with,comma", "usercmd")), "RegComma", "a comma in the root")

  local leader = vim.g.mapleader
  vim.g.mapleader = " "
  vim.api.nvim_create_user_command("RegHere", function() end, {})
  vim.api.nvim_create_user_command("RegElsewhere", function() end, {})
  vim.keymap.set("n", "<leader>zz", function() end)
  vim.keymap.set("n", "<c-q>", "")
  local passed, err = pcall(function()
    local cmds = audit.audit(root, "usercmd")
    eq(keys(cmds.matched), "RegHere")
    eq(keys(cmds.missing), "RegGone RegBuf")
    eq(keys(cmds.dynamic), "?")
    ok(vim.tbl_contains(cmds.unknown, "RegElsewhere"), "registered, declared nowhere")

    local maps = audit.audit(root, "keymap")
    eq(#maps.matched, 2, "leader and control keys match the editor's spelling")
    eq(#maps.missing, 1, "the x mapping was not made")
  end)
  vim.api.nvim_del_user_command("RegHere")
  vim.api.nvim_del_user_command("RegElsewhere")
  pcall(vim.keymap.del, "n", "<leader>zz")
  pcall(vim.keymap.del, "n", "<c-q>")
  vim.g.mapleader = leader
  if not passed then
    error(err, 0)
  end
end
