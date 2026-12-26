-- TESTS/lib_verb_flags_spec.lua -- an action switched off in the setup is not offered by `:Lib`, and a debounced
-- buffer call does not run for a buffer that is gone.

return function(H)
  local eq, ok = H.eq, H.ok
  local composer = require("lib.nvim.bindings.usercmd.composer")

  local function offers(name)
    for _, route in ipairs(composer.registry().Lib:spec().routes) do
      if route.path[1] == name then
        return true
      end
    end
    return false
  end

  local verb = require("lib.nvim_usrcmds.usrcmds").lib_verb
  verb({ cwd_here = false })
  ok(not offers("cwd-here"), "cwd_here = false: :Lib does not offer cwd-here")
  ok(offers("helptags"), "helptags is still there")
  pcall(vim.api.nvim_del_user_command, "Lib")
  verb({ cwd_here = true })
  ok(offers("cwd-here"), "cwd_here = true: :Lib offers cwd-here")
  pcall(vim.api.nvim_del_user_command, "Lib")

  -- cleanup events that a wipe of a hidden buffer does not fire: the pending timer stays
  local seen = {}
  local d = require("lib.nvim.debounce.buffer").new(function(bufnr)
    seen[#seen + 1] = bufnr
  end, { ms = 10, cleanup_events = { "BufLeave" } })
  local gone = vim.api.nvim_create_buf(false, true)
  local alive = vim.api.nvim_create_buf(false, true)
  d.call(gone)
  d.call(alive)
  vim.api.nvim_buf_delete(gone, { force = true })
  vim.wait(500, function()
    return #seen > 0
  end, 5)
  vim.wait(50)
  eq(table.concat(seen, ","), tostring(alive), "no call for the buffer that is gone")
  d.cancel_all()
  vim.api.nvim_buf_delete(alive, { force = true })
end
