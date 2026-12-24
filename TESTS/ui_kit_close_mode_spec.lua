-- TESTS/ui_kit_close_mode_spec.lua -- the mode a closing kit.input / kit.live_input leaves behind.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  -- A callback of live_input opens the next prompt: it is typed into at once.
  for _, how in ipairs({ { "<CR>", "on_submit" }, { "<Esc>", "on_cancel" } }) do
    for _, second in ipairs({ "input", "live_input" }) do
      typed.with(function(child)
        child.lua(
          [[local callback, second = ...
            kit.live_input({ [callback] = function()
              kit[second]({ on_submit = function(v) got[1] = v end })
            end })]],
          how[2],
          second
        )
        child.type("a" .. how[1])
        eq(child.mode().mode, "i", how[2] .. " -> " .. second .. ": Insert mode is on")
        child.type("dive<CR>")
        eq(child.wait("got[1]"), "dive", how[2] .. " -> " .. second .. ": what is typed is text")
        eq(child.mode().mode, "n", "and off after the last prompt")
      end)
    end
  end

  -- A prompt that is closed from elsewhere leaves the user's own Insert mode alone.
  for _, component in ipairs({ "input", "live_input", "sheet" }) do
    typed.with(function(child)
      child.lua(
        [[local file_win = vim.api.nvim_get_current_win()
          surf = kit[...]({ fields = { { name = "a" } } })
          vim.api.nvim_set_current_win(file_win)]],
        component
      )
      child.type("<Esc>itext")
      eq(child.mode().mode, "i", component .. ": typing in the file")
      child.lua("surf:close()")
      child.type("dd")
      eq(child.lua("return vim.api.nvim_get_current_line()"), "textdd", component .. ": still text")
    end)
  end
end
