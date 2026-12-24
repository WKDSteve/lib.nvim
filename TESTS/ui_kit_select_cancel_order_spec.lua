-- TESTS/ui_kit_select_cancel_order_spec.lua -- a question waiting in kit.ask behind a kit.select that is dismissed:
-- the select's on_cancel comes first, and the dialog it opens is answered before the question shows.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  dofile(dir .. "/typed_child.lua").with(function(child)
    child.lua([[
      -- the order is what counts here, not the moment in which a new question takes no answer
      require("lib.nvim.ui.kit.confirm").ASK_HOTKEY_GRACE_MS = 0
      local function say(what)
        return function(answer) got[#got + 1] = what .. "=" .. tostring(answer) end
      end
      kit.select({
        items = { "a", "b" },
        on_select = say("select"),
        on_cancel = function()
          kit.confirm({ question = "next step?", default = "Yes", on_answer = say("next") })
        end,
      })
      kit.ask({ question = "waiting?", default = "Yes", on_answer = say("ask") })]])
    local shows = [[table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false)):find(%q, 1, true)]]
    child.type("<Esc>")
    child.wait(shows:format("next step?"))
    H.eq(child.lua("return table.concat(got, ' ')"), "", "nobody has answered the waiting question")
    child.type("<CR>")
    H.eq(child.wait(shows:format("waiting?")) ~= nil, true)
    H.eq(child.lua("return table.concat(got, ' ')"), "next=true", "the next step came first")
    child.type("<CR>")
    H.eq(child.wait("got[2]"), "ask=true", "the waiting question is answered by the user")
    H.eq(child.lua([[return require("lib.nvim.ui.kit.modal").busy()]]), false, "nothing is held")
  end)
end
