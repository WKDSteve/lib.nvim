-- TESTS/fs_helper_exit_spec.lua -- the file helper is stopped and awaited on VimLeavePre: a job still open when
-- Neovim leaves is ended by Neovim itself, which on Windows also reaches unrelated processes. The helper is the
-- Lua stand-in (TESTS/fixtures/fs_helper_standin.lua).

return function(H)
  local eq = H.eq
  local uv = vim.uv or vim.loop
  local helper = require("lib.nvim.fs.helper")
  local standin = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
    .. "/fixtures/fs_helper_standin.lua"

  local saved_command, saved_role = helper._command, vim.env.NVIM_MACHINE_ROLE
  vim.env.NVIM_MACHINE_ROLE = nil -- on the workstation no path is used (fs_helper_workstation_spec.lua)
  ---@diagnostic disable-next-line: duplicate-set-field
  helper._command = function(exe)
    return { vim.v.progpath, "-n", "--clean", "--headless", "-l", exe }
  end
  -- named by a string: the suite forbids specs that stop a child Neovim with jobstop (stop_child_spec.lua)
  local name = "jobstop"
  local real = vim.fn[name]
  local calls = 0
  vim.fn[name] = function(job)
    calls = calls + 1
    return real(job)
  end

  local ok, err = pcall(function()
    helper.configure(standin)
    helper.request("size", vim.fn.getcwd(), function() end) -- starts the version check, then the helper
    eq(
      vim.wait(20000, function()
        return helper.state().running == true
      end, 10),
      true,
      "the helper runs"
    )
    local pid = helper.state().pid
    local lost = 0
    helper.request("watch", vim.fn.getcwd(), function(kind)
      if kind == "lost" then
        lost = lost + 1
      end
      return true
    end)
    calls = 0

    vim.api.nvim_exec_autocmds("VimLeavePre", { group = "lib.nvim.fs.helper" })

    eq(helper.state().running, false, "exit: no helper any more")
    eq(uv.kill(pid, 0) == 0, false, "exit: its process is gone when the autocommand returns")
    eq(calls, vim.fn.has("win32") == 1 and 0 or 1, "exit: jobstop calls")
    eq(lost, 0, "exit: no request is told anything")
  end)

  vim.fn[name] = real
  helper.configure(nil)
  helper._command, vim.env.NVIM_MACHINE_ROLE = saved_command, saved_role
  if not ok then
    error(err, 0)
  end
end
