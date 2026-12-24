-- TESTS/ui_kit_close_error_spec.lua -- an error in on_cancel is seen when the prompt was closed with `:q`, too.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  for _, component in ipairs({ "input", "live_input" }) do
    typed.with(function(child)
      child.lua(
        [[surf = kit[...]({ on_cancel = function() error("no such case") end })
          surf:on_close(function() got[1] = "ran" end)]],
        component
      )
      child.type("<C-o>:q<CR>")
      H.ok(child.wait("notified"):find("no such case", 1, true), component .. ": it is reported")
      H.eq(child.lua("return got[1]"), "ran", component .. ": the next close callback still runs")
      H.eq(child.mode().mode, "n", component .. ": and Insert mode is off")
    end)
  end
end
