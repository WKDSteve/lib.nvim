-- TESTS/notify_min_level_spec.lua — `notify.setup({ min_level = ... })`: nothing changes without it,
-- resolution by source / prefix, every reporting path, errors always shown, `:checkhealth`.

return function(H)
  local eq, ok = H.eq, H.ok
  local L = vim.log.levels
  local notify = require("lib.nvim.notify")
  local popup = notify.popup

  ---@type { msg: string, level: integer }[]
  local shown = {}
  local toasts = 0

  local function reset()
    shown, toasts = {}, 0
    popup.clear()
  end

  ---Runs what `vim.schedule` queued before this call.
  local function drain()
    local done = false
    vim.schedule(function()
      done = true
    end)
    vim.wait(1000, function()
      return done
    end, 5)
  end

  local function texts()
    return vim.tbl_map(function(e)
      return e.msg
    end, shown)
  end

  local saved_loaded = {
    ["ui.notify"] = package.loaded["ui.notify"],
    ["ui.kit.toast"] = package.loaded["ui.kit.toast"],
  }
  local saved_notify = vim.notify
  vim.notify = function(msg, level)
    shown[#shown + 1] = { msg = msg, level = level }
  end
  package.loaded["ui.notify"] = nil
  package.loaded["ui.kit.toast"] = {
    open = function()
      toasts = toasts + 1
      return {}
    end,
    inner_width = function()
      return 40
    end,
  }

  local good, err = pcall(function()
    local plain = notify.create("[gitsuite]")
    local sub = notify.create("[lsp.core.winbar]")
    local toasted = notify.create("[rules.nvim]", { popup = true, source = "rules" })
    local safe = notify.safe.create_safe("[logger]")
    local odd = notify.safe.create_safe("tasks:")

    -- Without a setting nothing is filtered, debug included.
    reset()
    plain.debug("d")
    safe.debug("s")
    notify.safe.schedule("raw", L.DEBUG)
    notify.safe.wrap()("wrapped", L.DEBUG)
    drain()
    eq(#shown, 4, "unconfigured: debug comes through on every path")
    eq(#popup.history(), 0, "unconfigured: a plain message is not put into the popup history")
    popup.deliver("[x] d", L.INFO)
    eq(toasts, 1, "unconfigured: toast as before")

    -- Below the level: not shown, kept in the history. At it: shown.
    notify.setup({ min_level = { gitsuite = "warn" } })
    reset()
    plain.debug("d")
    plain.info("i")
    plain.success("s")
    plain.warn("w")
    plain.error("e")
    eq(#shown, 2, "only warn and error: " .. vim.inspect(texts()))
    eq(shown[1].msg, "[gitsuite] w")
    local kept = popup.history("gitsuite")
    eq(#kept, 3, "the hidden ones are in the history")
    eq(kept[1].message, "[gitsuite] d")
    sub.info("other plugin")
    eq(#shown, 3, "another source is not touched")

    -- A second setup without min_level keeps the table.
    notify.setup({})
    reset()
    plain.info("i")
    eq(#shown, 0, "setup without min_level leaves it")

    -- Exact name, then first segment, then "*".
    notify.setup({
      min_level = { ["lsp.core.winbar"] = "debug", lsp = "warn", ["*"] = L.ERROR },
    })
    reset()
    sub.debug("exact")
    notify.create("[lsp.other]").info("segment")
    notify.create("[lsp.other]").warn("segment warn")
    plain.warn("star")
    notify.create("").warn("[lsp] from the message")
    notify.create("").info("no name at all")
    eq(
      vim.inspect(texts()),
      vim.inspect({
        "[lsp.core.winbar] exact",
        "[lsp.other] segment warn",
        "[lsp] from the message",
      })
    )

    -- The popup path: the source counts, not the prefix; no toast, no vim.notify, no :messages.
    notify.setup({ min_level = { rules = "warn", ["rules.nvim"] = "debug" } })
    reset()
    toasted.info("hidden", {})
    popup.deliver("hidden too", L.INFO, { source = "rules", messages = true })
    eq(toasts, 0, "no toast below the level")
    eq(#shown, 0, "no vim.notify below the level")
    eq(#popup.history("rules"), 2, "history keeps them")
    toasted.warn("visible")
    eq(toasts, 1)
    popup.deliver("[rules] by the message prefix", L.INFO)
    eq(toasts, 1, "a direct delivery without source is filtered by its prefix")

    -- The safe paths.
    notify.setup({ min_level = { logger = "warn", tasks = "warn", raw = "warn" } })
    reset()
    safe.info("a")
    odd.info("b")
    notify.safe.schedule("[raw] c", L.INFO)
    notify.safe.defer("[raw] d", L.INFO)
    notify.safe.wrap()("[raw] e", L.INFO)
    notify.safe.notify("[raw] f", L.INFO, nil, "wrap")
    drain()
    eq(#shown, 0, "hidden on every safe path: " .. vim.inspect(texts()))
    eq(#popup.history(), 6)
    safe.warn("w")
    notify.safe.wrap()("[raw] err", L.ERROR)
    drain()
    eq(#shown, 2)

    -- The notifier's own name decides, "*" does not override it a second time.
    notify.setup({ min_level = { tasks = "debug", ["*"] = "warn" } })
    reset()
    odd.debug("kept")
    drain()
    eq(#shown, 1, "a prefix without brackets keeps its name on the safe path")

    -- Errors cannot be hidden, and a level above error is refused with one warning.
    reset()
    notify.setup({ min_level = { gitsuite = L.OFF, lsp = "loud", cascade = "error" } })
    eq(#shown, 1, "one warning for all ignored entries")
    eq(shown[1].level, L.WARN)
    ok(shown[1].msg:find("gitsuite", 1, true) and shown[1].msg:find("loud", 1, true))
    reset()
    plain.info("ignored entry, so shown")
    plain.error("e")
    notify.create("[cascade]").error("e2")
    notify.create("[cascade]").warn("w2")
    eq(#shown, 3, vim.inspect(texts()))

    -- A hidden message is not "the last one": `:Lib notify last` opens the last delivered one.
    notify.setup({ min_level = { gitsuite = "warn", rules = "warn" } })
    reset()
    local opened
    local saved_viewer = package.loaded["lib.nvim.ui.kit.viewer"]
    package.loaded["lib.nvim.ui.kit.viewer"] = {
      open = function(o)
        opened = table.concat(o.lines, "\n")
      end,
    }
    popup.deliver("[other] delivered", L.WARN)
    plain.debug("hidden, plain path")
    popup.expand_last()
    local after_plain = opened
    popup.deliver("hidden, popup path", L.INFO, { source = "rules" })
    popup.expand_last()
    package.loaded["lib.nvim.ui.kit.viewer"] = saved_viewer
    eq(after_plain, "[other] delivered", "a hidden plain message does not become the last one")
    eq(opened, "[other] delivered", "nor a hidden popup delivery")

    -- A leading "[..]" of a message is a name only while a setting covers it: progress counters
    -- and the like are not collected for the whole session.
    local bare = notify.create("")
    bare.info("[17/500] copying")
    popup.deliver("[18/500] copying", L.INFO)
    bare.info("[covered.by.segment] x")
    notify.setup({ min_level = { covered = "warn" } })
    bare.info("[covered.by.segment] x")
    notify.setup({ min_level = { ["17/500"] = "warn", ["18/500"] = "warn", covered = "warn" } })
    local known = {}
    for _, entry in ipairs(require("lib.nvim.notify.internal.min_level").report().levels) do
      known[entry.key] = entry.known
    end
    eq(known["17/500"], false, "a name from a message is not kept unless an entry covers it")
    eq(known["18/500"], false, "also not from a popup delivery")
    eq(known.covered, true, "a covered one is kept for :checkhealth")

    -- :checkhealth
    notify.setup({ min_level = { gitsuite = "warn", gitsiute = "warn", lsp = "info", x = "off" } })
    local out = {}
    local saved_health, saved_health_mod = {}, package.loaded["lib.health"]
    for _, kind in ipairs({ "start", "ok", "warn", "error", "info" }) do
      saved_health[kind] = vim.health[kind]
      vim.health[kind] = function(msg)
        out[#out + 1] = kind .. ": " .. msg
      end
    end
    package.loaded["lib.health"] = nil
    local checked, check_err = pcall(function()
      require("lib.health").check_notify_levels()
    end)
    for kind, fn in pairs(saved_health) do
      vim.health[kind] = fn
    end
    package.loaded["lib.health"] = saved_health_mod
    ok(checked, check_err)
    local report = table.concat(out, "\n")
    ok(report:find('ok: min_level "gitsuite" = warn', 1, true), report)
    ok(report:find('ok: min_level "lsp" = info', 1, true), "a first segment is a known name")
    ok(report:find('warn: min_level "gitsiute" = warn: no notifier', 1, true), report)
    ok(report:find('warn: min_level entry ignored: x = "off"', 1, true), report)

    -- An empty table clears.
    notify.setup({ min_level = {} })
    reset()
    plain.debug("d")
    eq(#shown, 1, "cleared")
  end)

  notify.setup({ min_level = {} })
  vim.notify = saved_notify
  for name in pairs({ ["ui.notify"] = true, ["ui.kit.toast"] = true }) do
    package.loaded[name] = saved_loaded[name]
  end
  popup.clear()
  if not good then
    error(err, 0)
  end
end
