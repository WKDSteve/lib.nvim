-- TESTS/ui_kit_message_log_unload_trim_spec.lua -- `unload_older` takes out the page that was loaded, not
-- what stands in its place after a live append trimmed the log to `max_entries`.

return function(H)
  local eq = H.eq
  local message_log = require("lib.nvim.ui.kit.message_log")

  local function entry(text)
    return { time_ms = 0, content = text }
  end

  local unloaded = {}
  local log = message_log.open({
    entries = { entry("a"), entry("b"), entry("c") },
    max_entries = 5,
    close_on_focus_lost = false,
    load_more = function()
      return { entry("old1"), entry("old2"), entry("old3") }
    end,
    on_unload = function(_, n)
      unloaded[#unloaded + 1] = n
    end,
  })

  local function contents()
    local out = {}
    for _, line in ipairs(log:text_lines()) do
      out[#out + 1] = line:match("%] (.*)$")
    end
    return table.concat(out, " ")
  end

  log:load_more("older")
  log:append({ entry("d") }) -- 7 entries, trimmed to 5: old1 and old2 go
  eq(contents(), "old3 a b c d", "the trim dropped two entries of the loaded page")

  eq(log:unload_older(), true, "a page is taken out")
  eq(contents(), "a b c d", "only what was left of the page goes")
  eq(unloaded[1], 3, "the caller hears the size of the page it loaded")

  log:close()
end
