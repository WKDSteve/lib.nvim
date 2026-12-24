-- TESTS/buffer_hold_spec.lua — lib.nvim.buffer.hold: a place or a range is found again after edits
-- around it, and is lost (nil) once it was changed, deleted or its buffer was read again.

return function(H)
  local eq, ok = H.eq, H.ok
  local api = vim.api
  local hold = require("lib.nvim.buffer.hold")
  local ns = api.nvim_create_namespace("lib.nvim.buffer.hold")
  local LINES = { "one", "see: here", "three" }
  local bufs = {}

  local function new(lines)
    local buf = api.nvim_create_buf(true, false)
    bufs[#bufs + 1] = buf
    api.nvim_set_current_buf(buf)
    vim.bo[buf].undolevels = 1000
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.cmd("let &undolevels = &undolevels") -- closes the undo block
    return buf
  end
  local function keys(text)
    return function()
      vim.cmd("silent normal! " .. vim.keycode(text))
    end
  end
  local function cmd(text)
    return function()
      vim.cmd("silent " .. text)
    end
  end
  local function marks(buf)
    return #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
  end
  ---Hold, edit, release: "l,c-l,c" or "nil".
  local function after(lines, from, to, edit)
    local buf = new(lines)
    api.nvim_win_set_cursor(0, { from[1] + 1, from[2] })
    local release = hold(buf, from, to)
    edit(buf)
    local at = release()
    eq(release(), nil, "a second call answers nil")
    if api.nvim_buf_is_loaded(buf) then
      eq(marks(buf), 0, "no mark is left")
    end
    return at and ("%d,%d-%d,%d"):format(at[1], at[2], at[3], at[4]) or "nil"
  end

  -- ── a place ─────────────────────────────────────────────────────────────────
  local function set_lines(first, last, lines)
    return function(buf)
      api.nvim_buf_set_lines(buf, first, last, false, lines)
    end
  end
  local place = {
    { "nothing happened", function() end, "1,5-1,5" },
    { "typed in front", keys("Iab "), "1,8-1,8" },
    { "typed at the end", keys("Aabc"), "1,5-1,5" },
    { "typed at the place", keys("iabc"), "1,8-1,8" },
    { "a part of the line replaced", cmd("2s/see/look at/"), "1,9-1,9" },
    { "the rest of the line deleted", keys("D"), "1,5-1,5" },
    { "a deleted part brought back", keys("hhDu"), "1,5-1,5" },
    { "a line added above", set_lines(0, 0, { "zero", "zero" }), "3,5-3,5" },
    { "the line above deleted", keys("kdd"), "0,5-0,5" },
    { "the line moved", cmd("2move 0"), "0,5-0,5" },
    { "the line joined to the one above", keys("kJ"), "0,9-0,9" },
    { "the line broken at the place", keys("i<CR>"), "2,0-2,0" },
    { "the line deleted", keys("dd"), "nil" },
    { "the line deleted, undone", keys("ddu"), "nil" },
    { "the line deleted with others", keys("kd2j"), "nil" },
    { "the line replaced with cc", keys("ccnew"), "nil" },
    { "the line replaced with cc, undone", keys("ccnew<Esc>u"), "nil" },
    { "the line replaced by nvim_buf_set_lines", set_lines(1, 2, { "new line" }), "nil" },
    { "the line replaced by setline()", cmd("call setline(2, 'new line')"), "nil" },
    { "the line replaced by :s", cmd("2s/.*/new line/"), "nil" },
    { "the same line written again", set_lines(1, 2, { "see: here" }), "nil" },
    { "a formatter writes the whole buffer", set_lines(0, -1, LINES), "nil" },
    { "the buffer emptied", cmd("%delete"), "nil" },
    { "a second line after it is replaced", set_lines(2, 3, { "x", "y" }), "1,5-1,5" },
  }
  for _, case in ipairs(place) do
    eq(after(LINES, { 1, 5 }, nil, case[2]), case[3], "place: " .. case[1])
  end
  eq(after(LINES, { 1, 5 }, { 1, 5 }, keys("Iab ")), "1,8-1,8", "an empty range is a place")
  eq(after(LINES, { 1, 9 }, nil, keys("Aabc")), "1,12-1,12", "the place behind the last character")
  eq(after({ "one", "last" }, { 1, 2 }, nil, keys("dd")), "nil", "the last line deleted")
  eq(after({ "only" }, { 0, 2 }, nil, keys("dd")), "nil", "the only line deleted")

  local empty = {
    { "nothing happened", function() end, "1,0-1,0" },
    { "typed", keys("iabc"), "1,3-1,3" },
    { "a line added above", keys("Oxx"), "2,0-2,0" },
    { "the line above deleted", keys("kdd"), "0,0-0,0" },
    { "the line joined to the one above", keys("kJ"), "0,3-0,3" },
    { "the line deleted", keys("dd"), "nil" },
    { "the line deleted, undone", keys("ddu"), "nil" },
    { "the line deleted with the one above", keys("kdj"), "nil" },
    { "the line replaced", set_lines(1, 2, { "new" }), "nil" },
    { "a formatter writes the whole buffer", set_lines(0, -1, { "one", "", "three" }), "nil" },
  }
  for _, case in ipairs(empty) do
    eq(
      after({ "one", "", "three" }, { 1, 0 }, nil, case[2]),
      case[3],
      "place, empty line: " .. case[1]
    )
  end
  eq(after({ "one", "" }, { 1, 0 }, nil, keys("dd")), "nil", "an empty last line deleted")
  eq(after({ "one", "" }, { 1, 0 }, nil, keys("iabc")), "1,3-1,3", "an empty last line typed in")
  eq(after({ "" }, { 0, 0 }, nil, keys("iabc")), "0,3-0,3", "an empty buffer typed in")

  -- ── a range ─────────────────────────────────────────────────────────────────
  local range = {
    { "nothing happened", function() end, "1,5-1,9" },
    { "typed in front of it", keys("0iab "), "1,8-1,12" },
    { "typed at its start", keys("iabc"), "1,8-1,12" },
    { "typed at its end", keys("Aabc"), "1,5-1,9" },
    { "a line added above", set_lines(0, 0, { "zero" }), "2,5-2,9" },
    { "typed inside", keys("lix"), "nil" },
    { "a part deleted", keys("x"), "nil" },
    { "deleted", keys("D"), "nil" },
    { "deleted, undone", keys("Du"), "nil" },
    { "replaced with the same text", keys("ciwhere"), "nil" },
    { "the line deleted", keys("dd"), "nil" },
    { "a formatter writes the whole buffer", set_lines(0, -1, LINES), "nil" },
  }
  for _, case in ipairs(range) do
    eq(after(LINES, { 1, 5 }, { 1, 9 }, case[2]), case[3], "range: " .. case[1])
  end
  local whole = { "a", "same", "same", "same", "z" }
  local whole_cases = {
    { "nothing happened", function() end, "1,0-3,0" },
    { "a line added above", set_lines(0, 0, { "zero" }), "2,0-4,0" },
    { "a line inside changed", set_lines(2, 3, { "other" }), "nil" },
    { "a line inside deleted", keys("jdd"), "nil" },
    { "deleted, the same text follows", keys("2dd"), "nil" },
    { "indented", keys("2>>"), "nil" },
  }
  for _, case in ipairs(whole_cases) do
    eq(after(whole, { 1, 0 }, { 3, 0 }, case[2]), case[3], "whole lines: " .. case[1])
  end

  -- the text up to the end of the buffer goes: the mark ends behind the last line
  for _, case in ipairs({
    { "its last line", { "a", "b", "c" }, { 2, 1 }, 2, 3 },
    { "its last line, an empty one", { "a", "b", "" }, { 2, 0 }, 2, 3 },
    { "all of it", { "a", "b", "c" }, { 2, 1 }, 1, 3 },
  }) do
    eq(
      after(case[2], { 1, 0 }, case[3], function(buf)
        api.nvim_buf_set_lines(buf, case[4], case[5], false, {})
      end),
      "nil",
      "range at the end of the buffer: " .. case[1]
    )
  end

  -- ── the buffer ──────────────────────────────────────────────────────────────
  local file = vim.fn.tempname() .. "-hold.txt"
  vim.fn.writefile(LINES, file)
  for what, to in pairs({ place = false, range = { 1, 9 } }) do
    local function on_file(edit)
      local buf = vim.fn.bufadd(file)
      vim.fn.bufload(buf)
      api.nvim_set_current_buf(buf)
      local release = hold(buf, { 1, 5 }, to or nil)
      edit(buf)
      local at = release()
      if api.nvim_buf_is_valid(buf) then
        api.nvim_buf_delete(buf, { force = true })
      end
      return at
    end
    ok(on_file(function() end) ~= nil, what .. ": the file as it is")
    eq(on_file(cmd("edit!")), nil, what .. ": read again with :edit!")
    eq(on_file(cmd("noautocmd edit!")), nil, what .. ": also without autocommands")
    eq(
      on_file(function(buf)
        vim.bo[buf].autoread = true
        vim.fn.writefile({ "zero", "one", "see: here, and more" }, file)
        vim.cmd("silent checktime")
        eq(api.nvim_buf_get_lines(buf, 0, 1, false)[1], "zero", what .. ": the new text is there")
      end),
      nil,
      what .. ": changed on disk and read by :checktime"
    )
    vim.fn.writefile(LINES, file)
    eq(on_file(cmd("bunload!")), nil, what .. ": the buffer is unloaded")
    eq(
      on_file(function(buf)
        vim.cmd("silent bunload!")
        vim.fn.bufload(buf)
      end),
      nil,
      what .. ": unloaded and loaded again"
    )
    eq(on_file(cmd("bwipeout!")), nil, what .. ": the buffer is gone")
  end
  vim.fn.delete(file)

  -- ── the marks ───────────────────────────────────────────────────────────────
  local buf = new(LINES)
  local first, second = hold(0, { 1, 5 }), hold(buf, { 1, 5 }, { 1, 9 })
  local other = new({ "elsewhere" })
  eq(marks(other), 0, "0 is the buffer that was current then")
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    for _, key in ipairs({
      "hl_group",
      "virt_text",
      "virt_lines",
      "sign_text",
      "conceal",
      "line_hl_group",
    }) do
      eq(mark[4][key], nil, "a mark shows nothing: " .. key)
    end
  end
  ok(first() ~= nil, "released from another buffer")
  ok(second() ~= nil, "two holds do not get in each other's way")
  eq(marks(buf), 0, "and none is left")
  eq(api.nvim_get_current_buf(), other, "the focus stays")
  ok(not pcall(hold, buf, { 9, 0 }), "a line that is not there is an error")
  ok(not pcall(hold, buf, { 1, 99 }), "a column that is not there too")
  ok(not pcall(hold, buf, { 1, 5 }, { 1, 2 }), "and an end before the start")
  eq(marks(buf), 0, "which leaves no mark")

  for _, b in ipairs(bufs) do
    pcall(api.nvim_buf_delete, b, { force = true })
  end
end
