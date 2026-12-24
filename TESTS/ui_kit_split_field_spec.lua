---@diagnostic disable: need-check-nil
-- TESTS/ui_kit_split_field_spec.lua -- a newline pasted or typed into a prompt of one line. It split the field:
-- the text after it was out of sight, was not submitted, and in a secret prompt no mask covered it.

return function(H)
  local eq = H.eq
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  local typed = dofile(dir .. "/typed_child.lua")

  local open = [[local component, opts = ...
    opts.on_submit = function(v) got[#got + 1] = v end
    surf = kit[component](opts)]]
  local lines = "table.concat(vim.api.nvim_buf_get_lines(surf.bufnr, 0, -1, false), '|')"

  for _, component in ipairs({ "input", "live_input" }) do
    typed.with(function(child)
      child.lua(open, component, { default = "abcd" })
      child.type("<Left><Left>")
      child.paste("one\ntwo\n")
      eq(child.lua("return " .. lines), "abone two cd", component .. ": a paste stays on one line")
      child.type("X<CR>")
      eq(child.wait("got[1]"), "abone two Xcd", component .. ": and the cursor in the text")

      child.lua(open, component, {})
      child.type("one<C-j>two<CR>")
      eq(child.wait("got[2]"), "one two", component .. ": all of it is submitted, <CR> typed ahead")
    end)
  end

  -- The query of a list: the whole of it filters, and stays in sight.
  for _, component in ipairs({ "picker", "compare" }) do
    typed.with(function(child)
      child.lua(
        [[local component = ...
          handle = kit[component]({
            items = { "one", "one two", "two" },
            render = function(item, surf) surf:set_lines({ item }) end,
          })
          slots = component == "compare" and handle.slots() or handle.slots
          function results()
            return vim.trim(table.concat(vim.api.nvim_buf_get_lines(slots.results.bufnr, 0, -1, false), "|"))
          end]],
        component
      )
      child.paste("one\ntwo\n")
      eq(child.wait("results() == 'one two'"), true, component .. ": all of the paste filters")
      eq(child.lua("return vim.api.nvim_buf_line_count(slots.prompt.bufnr)"), 1, component)
      eq(child.lua("return vim.api.nvim_get_current_line()"), "one two", component)
    end)
  end

  -- A secret: every character of the joined line is masked, with a button row under it as well.
  for _, buttons in ipairs({ false, true }) do
    typed.with(function(child)
      local row = buttons and { { id = "submit", label = "OK" } } or nil
      child.lua(open, "input", { secret = true, buttons = row })
      child.type("a")
      child.paste("bc\nde\n")
      eq(child.lua([[return vim.api.nvim_buf_get_lines(surf.bufnr, 0, 1, false)[1] ]]), "abc de")
      eq(
        child.lua([[local n = 0
          for name, ns in pairs(vim.api.nvim_get_namespaces()) do
            if name:find("lib_kit_input_secret_", 1, true) then
              for _, m in ipairs(vim.api.nvim_buf_get_extmarks(surf.bufnr, ns, 0, -1, { details = true })) do
                n = n + (m[4].conceal == "*" and m[4].end_col - m[3] or 0)
              end
            end
          end
          return n]]),
        6,
        "a pasted secret is masked to its end"
      )
      child.type("<CR>")
      eq(child.wait("got[1]"), "abc de")
    end)
  end
end
