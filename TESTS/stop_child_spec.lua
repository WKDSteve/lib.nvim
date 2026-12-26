-- TESTS/stop_child_spec.lua -- a child Neovim quits by itself; a `jobstop` on a running one can end the whole suite
-- on Windows (TESTS/support/stop_child.lua).

return function(H)
  local eq = H.eq
  local dir = vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2)))
  local stop = dofile(dir .. "/support/stop_child.lua")

  local function child()
    return vim.fn.jobstart(
      { vim.v.progpath, "-n", "-i", "NONE", "-u", "NONE", "--embed", "--headless" },
      { rpc = true }
    )
  end

  local chan = child()
  eq(vim.rpcrequest(chan, "nvim_eval", "1"), 1, "stop_child: the child runs")
  eq(stop(chan), 0, "stop_child: it quit by itself")

  -- one that waits for the rest of a command
  chan = child()
  vim.rpcrequest(chan, "nvim_input", "f")
  eq(stop(chan), 0, "stop_child: also out of a pending command")

  -- no spec stops a child another way
  local found = {}
  for name, kind in vim.fs.dir(dir, { depth = 2 }) do
    local skip = name == "support/stop_child.lua"
      or name == "stop_child_spec.lua"
      or name == "cross_detached_spec.lua" -- its jobstop is a stand-in
    if kind == "file" and name:find("%.lua$") and not skip then
      for line in io.lines(dir .. "/" .. name) do
        if line:find("fn.jobstop", 1, true) then
          found[#found + 1] = name
          break
        end
      end
    end
  end
  table.sort(found)
  eq(table.concat(found, " "), "", "stop_child: specs that call jobstop")
end
