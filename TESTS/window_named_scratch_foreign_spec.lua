-- TESTS/window_named_scratch_foreign_spec.lua -- open_named_scratch never writes its lines into an
-- open file of the user that has the asked name.

return function(H)
  local eq, ok = H.eq, H.ok
  local open = require("lib.nvim.window.open_named_scratch")
  local api = vim.api

  local made = {}
  local function o(name, lines)
    vim.cmd("silent! only")
    local b = open(name, lines)
    made[#made + 1] = b
    return b
  end
  local function lines_of(b)
    return table.concat(api.nvim_buf_get_lines(b, 0, -1, false), "|")
  end

  -- loaded (opened and edited) and listed but not loaded (`:badd`, the argument list)
  for _, loaded in ipairs({ true, false }) do
    local what = loaded and "loaded file" or "listed file"
    local file = vim.fn.tempname() .. "-mine.txt"
    vim.fn.writefile({ "on disk" }, file)
    local theirs = vim.fn.bufadd(file)
    vim.bo[theirs].buflisted = true
    if loaded then
      vim.fn.bufload(theirs)
      api.nvim_buf_set_lines(theirs, 0, -1, false, { "unsaved work" })
    end
    made[#made + 1] = theirs

    local scratch = o(file, { "log" })
    ok(scratch ~= theirs, what .. ": another buffer")
    eq(lines_of(scratch), "log", what .. ": it has the lines")
    eq(vim.bo[scratch].buftype, "nofile", what .. ": and is a scratch buffer")
    ok(api.nvim_buf_get_name(scratch):find("[scratch]", 1, true), what .. ": named after the file")
    eq(vim.bo[theirs].buftype, "", what .. ": the file keeps its buftype")
    vim.fn.bufload(theirs)
    eq(lines_of(theirs), loaded and "unsaved work" or "on disk", what .. ": and its text")

    eq(o(file, { "again" }), scratch, what .. ": the same scratch buffer the next time")
    eq(lines_of(scratch), "again", what .. ": with the new lines")

    -- the second name is taken by a file as well
    api.nvim_buf_delete(scratch, { force = true })
    local second = vim.fn.bufadd(file .. " [scratch]")
    vim.fn.bufload(second)
    api.nvim_buf_set_lines(second, 0, -1, false, { "also mine" })
    made[#made + 1] = second
    local third = o(file, { "log" })
    ok(third ~= second and third ~= theirs, what .. ": a third name")
    eq(lines_of(second), "also mine", what .. ": the second file is untouched")

    vim.fn.delete(file)
  end

  -- an editable buffer of another kind is not overwritten either
  local acwrite = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(acwrite, "remote://notes")
  vim.bo[acwrite].buftype = "acwrite"
  api.nvim_buf_set_lines(acwrite, 0, -1, false, { "remote text" })
  made[#made + 1] = acwrite
  ok(o("remote://notes", { "log" }) ~= acwrite, "acwrite: another buffer")
  eq(lines_of(acwrite), "remote text", "acwrite: its text stays")

  -- a scratch buffer not made here is reused as before
  local nofile = api.nvim_create_buf(false, true)
  api.nvim_buf_set_name(nofile, "other://scratch")
  made[#made + 1] = nofile
  eq(o("other://scratch", { "log" }), nofile, "nofile: the same buffer")

  vim.cmd("silent! only | enew")
  for _, b in ipairs(made) do
    pcall(api.nvim_buf_delete, b, { force = true })
  end
end
