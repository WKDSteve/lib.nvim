-- TESTS/composer_modifiers_spec.lua — composer completion behind command modifiers: `:silent Verb <Tab>`
-- passes the whole line to the completion function, so the modifier must not be taken for the command word.

return function(H)
  local eq = H.eq

  local composer = require("lib.nvim.bindings.usercmd.composer")
  composer.verb("LibModSpec", {
    routes = {
      { path = { "alpha" }, run = function() end },
      { path = { "beta" }, run = function() end },
    },
  })

  local function complete(line)
    return table.concat(vim.fn.getcompletion(line, "cmdline"), ",")
  end

  for _, prefix in ipairs({
    "",
    "silent ",
    "sil! ",
    "tab ",
    "vert silent! ",
    "3verbose ",
    "keepjumps botright ",
  }) do
    eq(complete(prefix .. "LibModSpec "), "alpha,beta", "subcommands behind '" .. prefix .. "'")
    eq(complete(prefix .. "LibModSpec al"), "alpha", "a lead behind '" .. prefix .. "'")
  end

  pcall(vim.api.nvim_del_user_command, "LibModSpec")
end
