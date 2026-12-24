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

  local function health_report()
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
    return table.concat(out, "\n")
  end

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
    local report = health_report()
    ok(report:find('ok: min_level "gitsuite" = warn', 1, true), report)
    ok(report:find('ok: min_level "lsp" = info', 1, true), "a first segment is a known name")
    ok(report:find('warn: min_level "gitsiute" = warn: no notifier', 1, true), report)
    ok(report:find('warn: min_level entry ignored: x = "off"', 1, true), report)

    -- An empty table clears.
    notify.setup({ min_level = {} })
    reset()
    plain.debug("d")
    eq(#shown, 1, "cleared")

    -- Keys are compared without case; :checkhealth spells the name as the plugin does.
    local cased = notify.create("[CaseProbe.nvim]")
    notify.setup({ min_level = { ["caseprobe.NVIM"] = "warn" } })
    reset()
    cased.info("hidden")
    cased.warn("shown")
    eq(vim.inspect(texts()), vim.inspect({ "[CaseProbe.nvim] shown" }), "keys ignore case")
    local cased_report = health_report()
    ok(cased_report:find('ok: min_level "CaseProbe.nvim" = warn', 1, true), cased_report)

    -- Two spellings of one name: the lower level counts, the other one is named.
    reset()
    notify.setup({ min_level = { CaseProbe = "error", caseprobe = "info" } })
    eq(#shown, 1, "one warning for the doubled name")
    ok(shown[1].msg:find('CaseProbe = "error" (same name as caseprobe)', 1, true), shown[1].msg)
    reset()
    cased.info("the lower level of the two")
    eq(#shown, 1)

    -- A key covers the modules below it at a dot; the longest key wins, "*" comes last.
    local root = notify.create("[tree.nvim]")
    local below = notify.create("[tree.nvim.deps]")
    local deeper = notify.create("[tree.nvim.deps.view]")
    local beside = notify.create("[tree.nvimx]")
    notify.setup({ min_level = { ["tree.nvim"] = "warn" } })
    reset()
    root.info("root")
    below.info("below")
    deeper.info("deeper")
    beside.info("beside")
    eq(vim.inspect(texts()), vim.inspect({ "[tree.nvimx] beside" }), "up to the dot")
    local tree_report = health_report()
    ok(tree_report:find('ok: min_level "tree.nvim" = warn', 1, true), tree_report)

    notify.setup({
      min_level = { ["tree.nvim"] = "warn", ["tree.nvim.deps"] = "debug", ["*"] = "error" },
    })
    reset()
    root.info("shorter key")
    below.info("longer key")
    deeper.info("longer key, below it")
    beside.warn("star")
    eq(
      vim.inspect(texts()),
      vim.inspect({
        "[tree.nvim.deps] longer key",
        "[tree.nvim.deps.view] longer key, below it",
      })
    )

    -- Hidden messages have a ring of their own: they push out nothing that was shown.
    local noisy = notify.create("[noisy]")
    local messages = require("lib.nvim.messages")
    notify.setup({ min_level = { noisy = "warn" } })
    reset()
    popup.deliver("first error", L.ERROR, { source = "keep", messages = false })
    popup.deliver("first shown", L.WARN, { source = "keep" })
    -- a full ring, as after a long session: a count alone would not show what went in
    for i = 1, 1000 do
      messages.push({ content = "filler" .. i })
    end
    for i = 1, 300 do
      noisy.info("n" .. i)
    end
    local leaked = vim.tbl_filter(function(e)
      return e.content:find("[noisy]", 1, true) ~= nil
    end, messages.snapshot())
    eq(#leaked, 0, "a hidden message takes no place in lib.nvim.messages")
    local all = popup.history()
    eq(#all, 52, "two delivered ones and the last 50 hidden ones")
    eq(all[1].message, "first error")
    eq(all[2].message, "first shown")
    eq(all[3].message, "[noisy] n251")
    eq(all[52].message, "[noisy] n300")
    ok(all[3].hidden and not all[1].hidden and not all[2].hidden, "hidden ones are marked")

    -- and delivered ones push out no hidden one
    for i = 1, 250 do
      popup.deliver("d" .. i, L.WARN, { source = "keep" })
    end
    eq(#popup.history("noisy"), 50)
    eq(#popup.history("keep"), 200)

    -- Both rings come out in the order of arrival, also within one second.
    reset()
    local saved_date = os.date
    rawset(os, "date", function()
      return "12:00:00"
    end)
    local mixed, mix_err = pcall(function()
      popup.deliver("a", L.WARN)
      noisy.info("b")
      popup.deliver("c", L.WARN)
      noisy.info("d")
    end)
    rawset(os, "date", saved_date)
    ok(mixed, mix_err)
    eq(
      vim.inspect(vim.tbl_map(function(e)
        return e.message
      end, popup.history())),
      vim.inspect({ "a", "[noisy] b", "c", "[noisy] d" })
    )

    -- The buffer of :Lib notify history tells them apart.
    local buf = popup.show_history()
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    vim.api.nvim_buf_delete(buf, { force = true })
    eq(
      vim.inspect(lines),
      vim.inspect({
        "12:00:00 WARN  a",
        "12:00:00 INFO  (hidden) [noisy] b",
        "12:00:00 WARN  c",
        "12:00:00 INFO  (hidden) [noisy] d",
      })
    )
    local ring_report = health_report()
    ok(ring_report:find("hidden messages kept for `:Lib notify history`: 2", 1, true), ring_report)

    -- clear reaches both rings.
    popup.clear("noisy")
    eq(#popup.history(), 2, "clear(source) drops the hidden ones of that source")
    noisy.info("e")
    popup.clear()
    eq(#popup.history(), 0, "clear() drops both")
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
