-- TESTS/typed_child.lua -- a second Neovim that a spec types into. Not a spec: `dofile` it.
--
-- The headless runner never stands in Insert mode, and keys fed from Lua are not worked off like typed ones. What a
-- prompt does to the mode, or to keys typed after it closed, only shows in a Neovim that waits for input.

local T = {}

---@param lib_root string
---@return table child `lua(code, ...)`, `type(keys)`, `wait(code, msg)`, `mode()`, `stop()`
function T.new(lib_root)
  local chan = vim.fn.jobstart(
    { vim.v.progpath, "-n", "-i", "NONE", "-u", "NONE", "--embed", "--headless" },
    { rpc = true }
  )
  assert(chan > 0, "the child Neovim starts")
  local child = {}

  function child.mode()
    return vim.rpcrequest(chan, "nvim_get_mode")
  end

  --- Run Lua in the child. A child that waits for the rest of a command would never answer: that is an error here.
  function child.lua(code, ...)
    local mode = child.mode()
    assert(not mode.blocking, "the child waits for more keys in mode " .. mode.mode)
    return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
  end

  function child.paste(text)
    vim.rpcrequest(chan, "nvim_paste", text, true, -1)
  end

  --- Type `keys` and wait until they are worked off (the next request runs from the child's main loop).
  function child.type(keys)
    vim.rpcrequest(chan, "nvim_input", keys)
    vim.wait(5000, function()
      return not child.mode().blocking and vim.rpcrequest(chan, "nvim_eval", "getchar(1)") == 0
    end, 10)
  end

  --- Wait until the Lua expression `code` is truthy in the child; its last value.
  function child.wait(code)
    local value
    vim.wait(5000, function()
      value = child.lua("return " .. code)
      return value ~= nil and value ~= vim.NIL and value ~= false
    end, 10)
    return value
  end

  function child.stop()
    pcall(vim.fn.jobstop, chan)
  end

  child.lua(
    [[vim.opt.runtimepath:prepend(...)
      _G.kit = require("lib.nvim.ui.kit")
      _G.got = {}
      vim.notify = function(m) _G.notified = (_G.notified or "") .. m end]],
    lib_root
  )
  return child
end

--- `fn(child)` with a fresh child that is stopped afterwards, whatever happens.
---@param fn fun(child: table)
function T.with(fn)
  local child = T.new(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))
  local ok, err = pcall(fn, child)
  child.stop()
  if not ok then
    error(err, 0)
  end
end

return T
