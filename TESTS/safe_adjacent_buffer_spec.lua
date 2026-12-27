-- TESTS/safe_adjacent_buffer_spec.lua -- the forced save passes over a buffer that was never loaded:
-- writing it raises E749, and it holds nothing to save.

return function(H)
  local eq = H.eq
  local api = vim.api
  local helper = require("lib.nvim.buf_win_tab.safe_adjacent_buffer")

  local before = api.nvim_get_current_buf()
  local file = vim.fn.tempname() .. "-loaded.txt"
  local other = vim.fn.tempname() .. "-listed.txt"
  vim.fn.writefile({ "on disk" }, file)
  vim.fn.writefile({ "keep me" }, other)

  vim.cmd.edit(vim.fn.fnameescape(file))
  local loaded = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(loaded, 0, -1, false, { "edited" })
  vim.bo[loaded].bufhidden = "hide"
  local scratch = api.nvim_create_buf(false, true)
  vim.cmd("keepalt buffer " .. scratch)

  -- listed, never loaded (`:badd`, a restored session), and the newest buffer of the list
  local unloaded = vim.fn.bufadd(other)
  vim.bo[unloaded].buflisted = true
  eq(api.nvim_buf_is_loaded(unloaded), false, "fixture: the buffer is not loaded")
  vim.cmd("balt " .. vim.fn.fnameescape(other))

  local ok, err = pcall(helper.save_last_normal_buffer)
  eq(ok, true, "an unloaded buffer does not make it raise: " .. tostring(err))
  eq(vim.fn.readfile(other)[1], "keep me", "the unloaded file is untouched")
  eq(vim.fn.readfile(file)[1], "edited", "the loaded file buffer is saved instead")

  api.nvim_set_current_buf(before)
  for _, b in ipairs({ loaded, unloaded, scratch }) do
    pcall(api.nvim_buf_delete, b, { force = true })
  end
  vim.fn.delete(file)
  vim.fn.delete(other)
end
