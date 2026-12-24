-- TESTS/ui_kit_message_log_hint_side_spec.lua -- the "more ..." hint of kit.message_log is on the side where the older
-- entries will appear: above with the newest entry last, below with `order = "newest_first"`.

return function(H)
  local kit = require("lib.nvim.ui.kit")
  for order, want in pairs({ newest_last = "0 more above", newest_first = "1 more below" }) do
    local log = assert(kit.message_log({
      order = order,
      entries = { { message = "old" }, { message = "new" } },
      load_more = function()
        return {}
      end,
    }))
    local hints = {}
    local marks = vim.api.nvim_buf_get_extmarks(log.surf.bufnr, -1, 0, -1, { details = true })
    for _, mark in ipairs(marks) do
      if mark[4].virt_lines then
        local text = mark[4].virt_lines[1][1][1]
        hints[#hints + 1] = mark[2] .. " " .. (text:match("more %a+") or text)
      end
    end
    log:close()
    H.eq(table.concat(hints, ","), want, order)
  end
end
