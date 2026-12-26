-- TESTS/ui_kit_chip_hidden_text_spec.lua -- a chip that says it is hidden computes no text; without `visible` the
-- text decides.

return function(H)
  local eq = H.eq
  local chip = require("lib.nvim.ui.kit.chip")

  local calls, visible = 0, false
  local function text()
    calls = calls + 1
    return "zz-hidden"
  end

  chip.mount({
    id = "zz.hidden",
    text = text,
    visible = function()
      return visible
    end,
  })
  chip.refresh("zz.hidden")
  eq(calls, 0, "hidden: the text is not asked for")
  visible = true
  chip.refresh("zz.hidden")
  eq(calls, 1, "shown: asked once per refresh")
  chip.unmount("zz.hidden")

  calls = 0
  chip.mount({ id = "zz.plain", text = text })
  eq(calls, 1, "without `visible` the text decides")
  chip.unmount("zz.plain")
end
