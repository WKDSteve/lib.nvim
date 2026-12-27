-- TESTS/cross_detached_register_spec.lua -- lib.nvim.cross.detached: a register that can not be used is not
-- simply written over. No process is started; liveness and start times are stand-ins.

-- luacheck: globals io
return function(H)
  local eq, ok = H.eq, H.ok
  local detached = require("lib.nvim.cross.detached")

  local state = vim.fn.tempname() .. "_detached_register"
  vim.fn.mkdir(state .. "/lib.nvim", "p")
  local path = state .. "/lib.nvim/detached.json"

  local real_stdpath, real_start, real_open = vim.fn.stdpath, detached.start_time, io.open
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.fn.stdpath = function(what)
    if what == "state" then
      return state
    end
    return real_stdpath(what)
  end
  detached.start_time = function()
    return 1
  end

  local function write(text)
    local f = assert(real_open(path, "wb"))
    f:write(text)
    f:close()
  end
  local function slurp(p)
    local f = real_open(p, "rb")
    if not f then
      return nil
    end
    local text = f:read("*a")
    f:close()
    return text
  end

  local ran, err = pcall(function()
    -- a broken register is kept aside before a fresh one replaces it
    write("{ broken")
    ok(detached.track(4242, { name = "a" }), "track: works over a broken register")
    eq(slurp(path .. ".corrupt"), "{ broken", "track: the broken bytes are kept")

    -- a register that can not be read stays as it is
    local before = slurp(path)
    ---@diagnostic disable-next-line: duplicate-set-field
    io.open = function(name, mode)
      if name == path and mode == "rb" then
        return nil, "permission denied"
      end
      return real_open(name, mode)
    end
    eq(
      detached.track(4343, { name = "b" }),
      false,
      "track: refused while the register can not be read"
    )
    io.open = real_open
    eq(slurp(path), before, "the register is unchanged")
  end)

  io.open, vim.fn.stdpath, detached.start_time = real_open, real_stdpath, real_start
  vim.fn.delete(state, "rf")
  assert(ran, err)
end
