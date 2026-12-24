-- TESTS/notify_min_level_fast_spec.lua — a message hidden by `min_level`, reported from a fast event
-- while the popup module (which keeps it) is not loaded yet: its first `require` happens inside the
-- uv callback and must not raise. One fresh Neovim per reporting path, so that nothing is preloaded.

local CHILD = [==[
local repo, path, loader = arg[1], arg[2], arg[3]
if loader == "loader" then
  vim.loader.enable()
end
vim.opt.rtp:prepend(repo)

local INFO, WARN = vim.log.levels.INFO, vim.log.levels.WARN
-- what keeping a hidden message loads, the transitive modules included
local LAZY = {
  "lib.nvim.notify.popup",
  "lib.nvim.notify.internal.fast_event",
  "lib.lua.strings.core",
}

local shown = {}
vim.notify = function(msg)
  shown[#shown + 1] = msg
end

-- only `safe` and the setting: neither may bring the popup with it
local safe = require("lib.nvim.notify.safe")
require("lib.nvim.notify.internal.min_level").set({ probe = "warn" })

-- `notify.create` loads the popup with the facade: forget it again, as after a module reload
local function factory(create_opts)
  local notifier = require("lib.nvim.notify").create("[probe]", create_opts)
  for _, name in ipairs(LAZY) do
    package.loaded[name] = nil
  end
  return function()
    notifier.info("x")
  end
end

-- each returns what the fast event calls
local paths = {
  control = function()
    return function()
      safe.schedule("[probe] x", WARN)
    end
  end,
  schedule = function()
    return function()
      safe.schedule("[probe] x", INFO)
    end
  end,
  default_level = function()
    return function()
      safe.schedule("[probe] x")
    end
  end,
  defer = function()
    return function()
      safe.defer("[probe] x", INFO, nil, 1)
    end
  end,
  wrap = function()
    local wrapped = safe.wrap()
    return function()
      wrapped("[probe] x", INFO)
    end
  end,
  wrap_made_in_the_event = function()
    return function()
      safe.wrap()("[probe] x", INFO)
    end
  end,
  notify_schedule = function()
    return function()
      safe.notify("[probe] x", INFO)
    end
  end,
  notify_defer = function()
    return function()
      safe.notify("[probe] x", INFO, nil, "defer", 1)
    end
  end,
  notify_wrap = function()
    return function()
      safe.notify("[probe] x", INFO, nil, "wrap")
    end
  end,
  create_safe = function()
    local notifier = safe.create_safe("[probe]")
    return function()
      notifier.info("x")
    end
  end,
  create_safe_made_in_the_event = function()
    return function()
      safe.create_safe("[probe]").info("x")
    end
  end,
  factory = function()
    return factory()
  end,
  factory_popup = function()
    return factory({ popup = true })
  end,
}

local call = paths[path]()
local preloaded = vim.tbl_filter(function(name)
  return package.loaded[name] ~= nil
end, LAZY)

local fast, good, err, done = false, false, nil, false
local timer = assert(vim.uv.new_timer())
timer:start(0, 0, function()
  timer:close()
  fast = vim.in_fast_event()
  good, err = pcall(call)
  done = true
end)
vim.wait(5000, function()
  return done
end, 5)
-- what the call queued, a 1 ms deferral included
vim.wait(50)

-- `pcall`: after a failed first load this `require` raises again, and the report would lose `err`
local history = {}
local loaded, popup = pcall(require, "lib.nvim.notify.popup")
for _, entry in ipairs(loaded and popup.history() or {}) do
  history[#history + 1] = { message = entry.message, hidden = entry.hidden == true }
end
io.stdout:write(vim.json.encode({
  fast = fast,
  ok = good,
  err = tostring(err),
  preloaded = preloaded,
  shown = shown,
  history = history,
}))
]==]

return function(H)
  local eq, ok = H.eq, H.ok
  local spec = debug.getinfo(1, "S").source:sub(2)
  local repo = vim.fn.fnamemodify(spec, ":p:h:h")
  local script = H.tmpfile(".lua")
  local cache = H.tmpfile("-cache")
  vim.fn.writefile(vim.split(CHILD, "\n", { plain = true }), script)
  H.after_spec(function()
    vim.fn.delete(script)
    vim.fn.delete(cache, "rf")
  end)

  ---@param path string Key of `paths` in the child
  ---@param loader boolean|nil With `vim.loader`, as under a plugin manager
  local function report(path, loader)
    local label = path .. (loader and " (vim.loader)" or "")
    local cmd = { vim.v.progpath, "-n", "-i", "NONE", "--headless", "-u", "NONE", "-l", script }
    vim.list_extend(cmd, { repo, path, loader and "loader" or "plain" })
    local res = vim.system(cmd, { text = true, env = { XDG_CACHE_HOME = cache } }):wait(60000)
    eq(res.code, 0, label .. ": exit code; stderr: " .. tostring(res.stderr))
    -- an error of a callback that nothing catches ends up here
    eq(res.stderr, "", label .. ": nothing on stderr")
    local r = vim.json.decode(res.stdout)
    eq(r.fast, true, label .. ": called in a fast event")
    eq(r.ok, true, label .. ": no error: " .. r.err)
    return r, label
  end

  local function hidden(path, loader)
    local r, label = report(path, loader)
    if not path:find("^factory") then
      eq(#r.preloaded, 0, label .. ": preloaded " .. vim.inspect(r.preloaded))
    end
    eq(#r.shown, 0, label .. ": not shown: " .. vim.inspect(r.shown))
    eq(#r.history, 1, label .. ": kept: " .. vim.inspect(r.history))
    eq(r.history[1].message, "[probe] x", label)
    ok(r.history[1].hidden, label .. ": marked as hidden")
  end

  -- the child's filter and its `vim.notify` work: at the level the message comes out
  local control = report("control")
  eq(vim.inspect(control.shown), vim.inspect({ "[probe] x" }), "control: shown at the level")

  for _, path in ipairs({
    "schedule",
    "default_level",
    "defer",
    "wrap",
    "wrap_made_in_the_event",
    "notify_schedule",
    "notify_defer",
    "notify_wrap",
    "create_safe",
    "create_safe_made_in_the_event",
    "factory",
    "factory_popup",
  }) do
    hidden(path)
  end
  hidden("schedule", true)
end
