-- TESTS/fs_helper_workstation_spec.lua — on a machine with `NVIM_MACHINE_ROLE=workstation`
-- lib.nvim.fs.helper starts no program whatever names it: `configure()`, the provider and
-- `vim.g.lib_fs_helper` are refused as "auto" is, for the start and for `--version`; the refusal is told
-- once, `:checkhealth` warns about it and lib.nvim.fs.fast lists without the helper. The "program" is the
-- Lua stand-in (fixtures/fs_helper_standin.lua), so a gate that fails here starts nothing native.

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop

  local helper = require("lib.nvim.fs.helper")
  local fast = require("lib.nvim.fs.fast")

  local this = debug.getinfo(1, "S").source:sub(2)
  local standin = vim.fn.fnamemodify(this, ":p:h") .. "/fixtures/fs_helper_standin.lua"
  ok(uv.fs_stat(standin) ~= nil, "the stand-in is there: " .. standin)

  local saved_role = vim.env.NVIM_MACHINE_ROLE
  local saved_command, saved_notify = helper._command, vim.notify
  local saved_global = vim.g.lib_fs_helper
  local started = 0
  local notes = {}
  ---@diagnostic disable-next-line: duplicate-set-field
  helper._command = function(exe)
    started = started + 1
    return { vim.v.progpath, "-n", "--clean", "--headless", "-l", exe }
  end
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.notify = function(msg, level)
    notes[#notes + 1] = { msg = msg, level = level }
  end

  local sources = {
    {
      name = "configure()",
      set = function()
        helper.configure(standin)
      end,
    },
    {
      name = "the provider",
      set = function()
        helper.configure(nil)
        helper.set_mode_provider(function()
          return standin
        end)
      end,
    },
    {
      name = "vim.g.lib_fs_helper",
      set = function()
        helper.configure(nil)
        vim.g.lib_fs_helper = standin
      end,
    },
  }

  local ok_run, err = pcall(function()
    for _, source in ipairs(sources) do
      local name = source.name
      vim.env.NVIM_MACHINE_ROLE = "Workstation"
      helper.set_mode_provider(nil)
      vim.g.lib_fs_helper = nil
      source.set()
      notes, started = {}, 0

      local exe, why = helper.find()
      eq(exe, nil, name .. ": no program on the workstation")
      ok(
        why and why:find("refused", 1, true) and why:find("workstation", 1, true),
        name .. ": says the path is refused and why: " .. tostring(why)
      )
      eq((helper.available()), false, name .. ": not available")
      eq(helper.request("size", ".", function() end), nil, name .. ": a request is not taken")
      eq(helper.state().checking, false, name .. ": no --version check")
      eq((helper.version_of(standin)), nil, name .. ": version_of asks nothing")

      local lines = {}
      local function say(kind)
        return function(msg)
          lines[#lines + 1] = kind .. " " .. msg
        end
      end
      helper.health(say("ok"), say("info"), say("warn"))
      eq(#lines, 1, name .. ": health says one line")
      ok(
        lines[1]:find("^warn file helper: ") and lines[1]:find(standin, 1, true),
        name .. ": health warns and names the path: " .. tostring(lines[1])
      )

      ok(fast.tier() ~= "helper", name .. ": fs.fast uses the next tier")
      local listed, success
      fast.list_all(vim.fn.fnamemodify(standin, ":h"), { ignore = "none" }, function(paths, done)
        listed, success = paths, done
      end)
      vim.wait(10000, function()
        return success ~= nil
      end, 5)
      eq(success, true, name .. ": the listing ends well")
      ok(#(listed or {}) > 0, name .. ": and lists the files")

      vim.wait(200, function()
        return #notes > 0
      end, 5)
      vim.wait(50)
      eq(#notes, 1, name .. ": told once, however often it is asked")
      eq(notes[1].level, vim.log.levels.WARN, name .. ": as a warning")
      eq(started, 0, name .. ": no program was started")

      -- the same setting on any other machine: used
      vim.env.NVIM_MACHINE_ROLE = "default"
      eq((helper.find()), standin, name .. ": off the workstation the path is used")
    end

    -- the value as machine.lua reads it: any case, blanks around it ignored (lib.nvim.cross.machine_role)
    helper.set_mode_provider(nil)
    vim.g.lib_fs_helper = nil
    for _, role in ipairs({ "workstation ", " WorkStation", "\tWORKSTATION\r\n" }) do
      vim.env.NVIM_MACHINE_ROLE = role
      helper.configure(standin)
      started = 0
      eq((helper.find()), nil, vim.inspect(role) .. ": the workstation")
      eq(helper.request("size", ".", function() end), nil, vim.inspect(role) .. ": not taken")
      eq((helper.version_of(standin)), nil, vim.inspect(role) .. ": version_of asks nothing")
      eq(started, 0, vim.inspect(role) .. ": no program was started")
    end
    for _, role in ipairs({ "", "  ", "default", "workstations", "work station" }) do
      vim.env.NVIM_MACHINE_ROLE = role
      helper.configure(standin)
      eq((helper.find()), standin, vim.inspect(role) .. ": not the workstation")
    end
    vim.wait(50) -- the refusals above are told scheduled; keep them out of the next count

    -- "auto" and false stay quiet there: nobody named a program
    vim.env.NVIM_MACHINE_ROLE = "workstation"
    helper.set_mode_provider(nil)
    vim.g.lib_fs_helper = nil
    for _, mode in ipairs({ "auto", false }) do
      helper.configure(mode)
      notes = {}
      eq((helper.find()), nil, tostring(mode) .. ": none")
      vim.wait(50)
      eq(#notes, 0, tostring(mode) .. ": nothing to tell")
    end
  end)

  helper.configure(false)
  helper.set_mode_provider(nil)
  helper._command, vim.notify = saved_command, saved_notify
  vim.g.lib_fs_helper = saved_global
  vim.env.NVIM_MACHINE_ROLE = saved_role
  if not ok_run then
    error(err, 0)
  end
end
