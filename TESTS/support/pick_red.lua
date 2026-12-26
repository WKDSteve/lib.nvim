-- TESTS/support/pick_red.lua -- what a red fzf-lua case shows besides its screen: the versions, the terminal of fzf
-- as it is, the processes under it (a Neovim there is the helper of fzf-lua that has not ended) and the messages of
-- the embedded Neovim.
--
--   dofile(here .. "support/pick_red.lua")(lua)  -- `lua` runs a chunk in the embedded Neovim

local CHUNK = [==[
  local out = { "nvim " .. tostring(vim.version()) }
  local ok, fzf = pcall(function()
    return vim.system({ "fzf", "--version" }, { text = true }):wait(10000).stdout
  end)
  out[#out + 1] = "fzf " .. vim.trim(ok and fzf or tostring(fzf))
  -- not `nvim_get_proc_children`: on Linux it misses what another thread than the first one started, as fzf does
  local children = {}
  local listed, why = pcall(function()
    -- a list of all processes only on the runner of lib.nvim, never on a person's machine
    if (vim.env.LIB_PICK_ENGINES_REQUIRED or "") == "" then
      return
    end
    local cmd = vim.fn.has("win32") == 1
        and { "powershell", "-NoProfile", "-NonInteractive", "-Command",
          "Get-CimInstance Win32_Process | ForEach-Object { \"$($_.ProcessId) $($_.ParentProcessId) $($_.CommandLine)\" }" }
      or { "ps", "-A", "-o", "pid=,ppid=,args=" }
    for line in vim.gsplit(vim.system(cmd, { text = true }):wait(30000).stdout or "", "\n") do
      local pid, parent, args = line:match("^%s*(%d+)%s+(%d+)%s*(.-)%s*$")
      if pid then
        children[tonumber(parent)] = children[tonumber(parent)] or {}
        table.insert(children[tonumber(parent)], { pid = tonumber(pid), args = args })
      end
    end
  end)
  if not listed then out[#out + 1] = "processes: " .. tostring(why) end
  local function tree(pid, depth)
    for _, child in ipairs(children[pid] or {}) do
      out[#out + 1] = ("  "):rep(depth) .. child.pid .. " " .. child.args:sub(1, 400)
      tree(child.pid, depth + 1)
    end
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buf].buftype == "terminal" then
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      local pid = vim.b[buf].terminal_job_pid
      local running = vim.fn.jobwait({ vim.bo[buf].channel }, 0)[1] == -1
      out[#out + 1] = ("terminal %s, job %s, running %s, %d lines, of them not empty:"):format(
        vim.api.nvim_buf_get_name(buf), tostring(pid), tostring(running), #lines)
      for i, line in ipairs(lines) do
        if vim.trim(line) ~= "" then out[#out + 1] = ("  %d: %s"):format(i, line) end
      end
      if running then tree(pid, 1) end
    end
  end
  out[#out + 1] = "messages: " .. vim.fn.execute("messages")
  return table.concat(out, "\n")
]==]

---@param lua fun(code: string): any
---@return string
return function(lua)
  local ok, text = pcall(lua, CHUNK)
  return "\n-- more --\n" .. tostring(ok and text or ("not to be had: " .. tostring(text)))
end
