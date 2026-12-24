-- TESTS/spawn_shell_refusal_spec.lua -- cross.uv.spawn_command / spawn_shell_command on Windows: an
-- argument cmd.exe would read starts nothing. Nothing is ever started here: `uv.spawn` is a recorder
-- and `has("win32")` is stubbed, so the Windows branch runs on every system.
---@diagnostic disable: duplicate-set-field

return function(H)
  local eq, ok = H.eq, H.ok
  local loop = vim.uv or vim.loop
  local saved_spawn, saved_has, saved_notify = loop.spawn, vim.fn.has, vim.notify
  local spawned = {}
  loop.spawn = function(path, opts)
    spawned[#spawned + 1] = { path, unpack(opts.args) }
    return nil
  end
  vim.fn.has = function(feature)
    if feature == "win32" then
      return 1
    end
    return saved_has(feature)
  end
  vim.notify = function() end

  local okrun, err = pcall(function()
    local command = require("lib.nvim.cross.uv.spawn_command").spawn_project_command
    local shell = require("lib.nvim.cross.uv.spawn_shell_command")
    for _, word in ipairs({ "a&b", "a|b", "a>b", "%x%", "a^b", '"a', "a(1)", "a\nb" }) do
      local handle, why = command("tool", { args = { "--file", word } })
      eq(handle, nil, ("spawn_command %q: no handle"):format(word))
      ok(type(why) == "string", ("spawn_command %q: a reason"):format(word))
      handle, why = shell("tool", { "--file", word })
      eq(handle, nil, ("spawn_shell_command %q: no handle"):format(word))
      ok(type(why) == "string", ("spawn_shell_command %q: a reason"):format(word))
    end
    eq(#spawned, 0, "nothing was handed to uv.spawn: " .. vim.inspect(spawned))

    -- plain words, and shell syntax in `cmd` itself, go through as before
    command("npm run dev && echo done", { args = { "--port", "3000" } })
    shell("tool", { "plain", "words" })
    eq(spawned[1][3], "npm run dev && echo done --port 3000", "spawn_command: the line")
    eq(spawned[2][3], "tool plain words", "spawn_shell_command: the line")
    eq(#spawned, 2, "two starts")
  end)

  loop.spawn, vim.fn.has, vim.notify = saved_spawn, saved_has, saved_notify
  assert(okrun, err)
end
