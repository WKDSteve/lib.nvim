-- TESTS/window_is_border_spec.lua — lib.nvim.window.is_border: agrees with nvim_open_win on what a border is, and is
-- stricter only where it says so.

return function(H)
  local is_border = require("lib.nvim.window").is_border
  H.eq(is_border, require("lib.nvim.window.is_border"), "the aggregator offers it")

  local buf = vim.api.nvim_create_buf(false, true)

  --- Does Neovim open a float with this border?
  ---@param border any
  ---@return boolean
  local function opens(border)
    local opened, win = pcall(vim.api.nvim_open_win, buf, false, {
      relative = "editor",
      row = 1,
      col = 1,
      width = 5,
      height = 2,
      border = border,
    })
    if opened then
      vim.api.nvim_win_close(win, true)
    end
    return opened
  end

  --- The expected answer is Neovim's own; `want` pins it, so that a change there is seen as well.
  ---@param border any
  ---@param want boolean
  local function same(border, want)
    H.eq(opens(border), want, "nvim_open_win on " .. vim.inspect(border))
    H.eq(is_border(border), want, "is_border on " .. vim.inspect(border))
  end

  local ok, err = pcall(function()
    -- style names
    for _, name in ipairs({ "", "none", "single", "double", "rounded", "solid", "shadow" }) do
      same(name, true)
    end
    for _, name in ipairs({ "foo", "Rounded", "thick", "+,-,+,|,+,-,+,|" }) do
      same(name, false)
    end
    -- not every 0.11 has it: whatever this one says
    H.eq(is_border("bold"), opens("bold"), "bold counts where Neovim knows it")
    for _, name in ipairs(vim.fn.getcompletion("set winborder=", "cmdline")) do
      same(name, true)
    end
    H.with_patched(vim.fn, "getcompletion", function()
      return { "none", "single" }
    end, function()
      H.eq(is_border("bold"), false, "bold is refused where 'winborder' does not know it")
      H.eq(is_border("rounded"), true, "the old names need no answer from 'winborder'")
    end)

    -- every way of leaving pieces empty, for each count
    for _, count in ipairs({ 1, 2, 4, 8 }) do
      for mask = 0, 2 ^ count - 1 do
        local border = {}
        for i = 1, count do
          border[i] = math.floor(mask / 2 ^ (i - 1)) % 2 == 1 and "x" or ""
        end
        H.eq(is_border(border), opens(border), "agrees on " .. vim.inspect(border))
      end
    end

    -- the pieces
    for _, border in ipairs({
      { "é" },
      { "e\204\129" }, -- a combining accent
      { { "a" } },
      { { "a", "Normal" } },
      { { "a", "" } },
      { { "a", "@markup.raw" } },
      { { "a", 0 } },
      { { "a", 5 } },
      { "a", { "b", "FloatBorder" } },
      { { "", "Normal" } },
      { "1", "2", "3", "4", "5", "6", "7", "8" },
    }) do
      same(border, true)
    end
    for _, border in ipairs({
      { "a", "b", "c" },
      { "1", "2", "3", "4", "5", "6", "7", "8", "9" },
      { 1 },
      { true },
      { vim.NIL },
      { "ab" },
      { "\229\173\151" }, -- a two-cell character
      { "\255" }, -- no UTF-8: drawn as <ff>
      { "\194\155" }, -- a C1 control: drawn as <9b>
      { "a", "ab" }, -- the second piece counts too
      { {} },
      { { 1 } },
      { { "ab", "Normal" } },
      { { "a", "Normal", "b" } },
      { { "a", 1.5 } },
      { { "a", true } },
      { { "a", { "Normal" } } },
      { { "a", vim.NIL } },
      { { "a", hl = "Normal" } },
      { "a", x = 1 },
    }) do
      same(border, false)
    end

    -- no border at all
    for _, value in ipairs({ 1, true, false, vim.NIL, print }) do
      H.eq(is_border(value), false, "is_border on " .. vim.inspect(value))
    end
    H.eq(is_border(nil), false, "nil is no border: an option that may be missing is the caller's")

    -- stricter than nvim_open_win, on purpose
    for _, border in ipairs({
      { "\27" },
      { "\n" },
      { "\t" },
      { "\0" },
      { "\127" },
      { { "a", "no such group" } },
      { { "a", "a\nb" } },
      { { "a", -1 } },
      { { "a", 2 ^ 31 } },
      {},
      { x = "a" },
    }) do
      H.eq(is_border(border), false, "refused: " .. vim.inspect(border))
    end

    -- a check only: the value stays as it is
    local border = { { "+", "Special" }, "-" }
    is_border(border)
    H.ok(vim.deep_equal(border, { { "+", "Special" }, "-" }), "the value is not changed")
  end)
  vim.api.nvim_buf_delete(buf, { force = true })
  if not ok then
    error(err, 0)
  end
end
