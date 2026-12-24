-- TESTS/composer_help_modifiers_spec.lua -- the help parser reads a command line behind command modifiers
-- (`:silent Verb `, `:vert Verb `) like completion does, and keeps them in the line it rebuilds.

return function(H)
  local eq, ok = H.eq, H.ok
  local help = require("lib.nvim.bindings.usercmd.composer.help")

  for _, prefix in ipairs({
    "silent ",
    "silent! ",
    "vert ",
    "tab ",
    "3verbose ",
    "silent keepjumps ",
  }) do
    local state = help.parse_line(prefix .. "Verb sub ar")
    ok(state, "parsed behind " .. prefix)
    eq(state.name, "Verb", "verb behind " .. prefix)
    eq(state.committed[1], "sub", "committed token behind " .. prefix)
    eq(state.lead, "ar", "lead behind " .. prefix)
    eq(state.base, prefix .. "Verb sub ", "the modifiers stay in the rebuilt line")
  end

  eq(help.parse_line("set number"), nil, "a builtin is still not a verb")
  eq(help.parse_line("silent set number"), nil, "nor behind a modifier")
end
