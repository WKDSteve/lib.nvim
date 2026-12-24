-- TESTS/ui_kit_foreign_prompt_spec.lua -- a prompt that is not the kit's (a Telescope or snacks.nvim picker), opened
-- from the callback of a kit prompt, is typed into at once. The stand-in does what they do: a float on a buffer of
-- 'buftype' "prompt", and `:startinsert`, which Neovim ignores while the closing prompt's Insert mode is on.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  local open = [[local component, buftype = ...
    local function foreign()
      local buf = vim.api.nvim_create_buf(false, true)
      vim.bo[buf].buftype = buftype
      vim.api.nvim_open_win(buf, true, { relative = "editor", row = 1, col = 1, width = 20, height = 1 })
      if buftype == "prompt" then
        vim.fn.prompt_setprompt(buf, "")
        vim.cmd("startinsert")
      end
    end
    kit[component]({
      items = { "a" },
      render = function() end,
      on_submit = component ~= "compare" and foreign or nil,
      on_close = component == "compare" and foreign or nil,
    })]]

  for component, key in pairs({
    input = "<CR>",
    live_input = "<CR>",
    picker = "<CR>",
    compare = "<Esc>",
  }) do
    typed.with(function(child)
      child.lua(open, component, "prompt")
      child.type("a" .. key)
      eq(child.mode().mode, "i", component .. ": the foreign prompt is in Insert mode")
      child.type("dive")
      eq(child.lua("return vim.api.nvim_get_current_line()"), "dive", component .. ": text")
    end)
    -- a float that is no prompt gets Normal mode, as before
    typed.with(function(child)
      child.lua(open, component, "nofile")
      child.type("a" .. key)
      eq(child.mode().mode, "n", component .. ": any other window is in Normal mode")
    end)
  end
end
