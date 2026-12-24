-- TESTS/ui_kit_prompt_default_spec.lua -- `default` of a kit.prompt list: the row <CR> answers with.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  dofile(dir .. "/typed_child.lua").with(function(child)
    local colors = { "red", "green", "blue" }
    for i, case in ipairs({
      { { default = "No" }, "false" },
      { { default = 2 }, "false" },
      { { default = "Yes" }, "true" },
      { {}, "false" }, -- the safe answer, as in kit.confirm
      { { default = "none of them" }, "false" },
      { { choices = colors }, "red" },
      { { default = "blue", choices = colors }, "blue" },
      { { default = 7, choices = colors }, "red" },
      { { default = "none of them", choices = colors }, "red" },
    }) do
      child.lua(
        [[local opts = ...
          opts.question = "Delete?"
          opts.on_answer = function(answer) got[#got + 1] = tostring(answer) end
          kit.prompt(opts)]],
        next(case[1]) and case[1] or vim.empty_dict()
      )
      child.type("<CR>")
      H.eq(child.wait(("got[%d]"):format(i)), case[2], vim.inspect(case[1]))
    end
  end)
end
