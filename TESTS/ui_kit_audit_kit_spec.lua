-- TESTS/ui_kit_audit_kit_spec.lua -- one case per finding of the audit of the ui.kit helpers (async,
-- create_on_missing, form, hook/select, live_input, modal).

return function(H)
  local eq, ok = H.eq, H.ok
  local uv = vim.uv or vim.loop
  local kit = require("lib.nvim.ui.kit")
  local modal = require("lib.nvim.ui.kit.modal")

  local function wait(fn)
    vim.wait(1000, fn, 5)
    vim.wait(20)
  end
  --- Press `keys` as a user would.
  local function press(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt!", false)
  end
  --- The float that is open, closed by something else than its own keys (`:q`).
  local function close_float()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(win).relative ~= "" then
        vim.api.nvim_win_close(win, true)
        return true
      end
    end
    return false
  end

  -- ── async.input with its own on_closed, and :q ─────────────────────────────
  do
    local told, result
    local co = kit.async.run(function()
      local value, cancelled = kit.async.input({
        on_closed = function()
          told = true
        end,
      })
      result = { value, cancelled }
    end)
    ok(close_float(), "async.input: a window to close")
    wait(function()
      return result ~= nil
    end)
    ok(told, "async.input: the caller's on_closed runs")
    eq(coroutine.status(co), "dead", "async.input: closing the window ends the wait")
    eq(result and result[2], true, "async.input: as cancelled")
  end

  -- ── on_cancel after :q may open a buffer with its autocommands ─────────────
  for _, component in ipairs({ "input", "live_input" }) do
    local fired, done = 0, false
    local id = vim.api.nvim_create_autocmd("BufNewFile", {
      callback = function()
        fired = fired + 1
      end,
    })
    kit[component]({
      on_cancel = function()
        vim.cmd.edit(vim.fn.tempname())
        done = true
      end,
    })
    ok(close_float(), component .. ": a window to close")
    wait(function()
      return done
    end)
    eq(fired, 1, component .. ": BufNewFile fires for what on_cancel opens after :q")
    ok(not modal.busy(), component .. ": nothing stays held")
    vim.api.nvim_del_autocmd(id)
    vim.cmd("silent! %bwipeout!")
  end

  -- ── live_input: <CR> inside the debounce ───────────────────────────────────
  do
    local seen = {}
    local surf = kit.live_input({
      debounce = 500,
      default = "",
      on_change = function(line)
        seen[#seen + 1] = "change:" .. line
      end,
      on_submit = function(line)
        seen[#seen + 1] = "submit:" .. line
      end,
    })
    vim.api.nvim_buf_set_lines(surf.bufnr, 0, -1, false, { "abc" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = surf.bufnr })
    press("<CR>")
    wait(function()
      return #seen >= 2
    end)
    eq(
      table.concat(seen, " "),
      "change:abc submit:abc",
      "live_input: the last input is told before it is submitted"
    )
  end

  -- ── form: a secret field, and skipping an expanded one ─────────────────────
  do
    kit.form({ fields = { { name = "token", secret = true } } })
    local buf = vim.api.nvim_get_current_buf()
    eq(vim.b[buf].ui_kit_secret, true, "form: a secret field is a secret prompt")
    close_float()
    wait(function()
      return not modal.busy()
    end)

    local got = {}
    for _, key in ipairs({ "<CR>", "<Esc>" }) do
      local values
      kit.form({
        fields = { { name = "dir", default = "~/x", expand_env = true } },
        on_submit = function(v)
          values = v
        end,
      })
      press(key)
      wait(function()
        return values ~= nil
      end)
      got[#got + 1] = values and values.dir
    end
    ok(got[1] and got[1]:sub(1, 1) ~= "~", "form: <CR> expands the default")
    eq(got[2], got[1], "form: skipping gives the same value")
  end

  -- ── a dialog hook: an item with a function, and the stand-in ───────────────
  do
    local items = { { name = "a", run = function() end }, { name = "b", run = function() end } }
    kit.set_dialog_hook(function(kind)
      if kind == "select" then
        return true, items[2]
      end
      return true, "x"
    end)
    local picked, at, cancelled
    kit.select({
      items = items,
      on_select = function(item, idx)
        picked, at = item, idx
      end,
      on_cancel = function()
        cancelled = true
      end,
    })
    wait(function()
      return picked ~= nil or cancelled
    end)
    eq(at, 2, "hook: an item with a function is found")
    ok(picked == items[2], "hook: and it is that item")

    local stand_in = kit.input({})
    for name, method in pairs(require("lib.nvim.ui.kit.surface").Surface or {}) do
      if type(method) == "function" and name:sub(1, 1) ~= "_" then
        eq(type(stand_in[name]), "function", "hook: the stand-in has " .. name)
      end
    end
    for _, name in ipairs({
      "close",
      "is_open",
      "is_valid",
      "on_close",
      "focus",
      "set_lines",
      "append_lines",
      "set_title",
    }) do
      eq(type(stand_in[name]), "function", "hook: the stand-in has " .. name)
    end
    eq(stand_in:is_valid(), false, "hook: the stand-in is not valid")
    kit.set_dialog_hook(nil)
  end

  -- ── modal: waiting callers keep their order, one dialog at a time ──────────
  do
    local order, release = {}, nil
    local hold = modal.hold()
    modal.on_free(function()
      order[#order + 1] = "A"
      release = modal.hold()
    end)
    modal.on_free(function()
      order[#order + 1] = "B"
    end)
    hold()
    wait(function()
      return #order > 0
    end)
    eq(table.concat(order, ","), "A", "modal: the second waits while the first holds")
    release()
    wait(function()
      return #order > 1
    end)
    eq(table.concat(order, ","), "A,B", "modal: then it runs")

    order = {}
    hold = modal.hold()
    modal.on_free(function()
      order[#order + 1] = "A"
    end)
    modal.on_free(function()
      order[#order + 1] = "B"
    end)
    hold()
    local again = modal.hold() -- busy before the scheduled run comes
    again()
    wait(function()
      return #order > 1
    end)
    eq(table.concat(order, ","), "A,B", "modal: in the order they subscribed")
  end

  -- ── create_on_missing: "c" is Cancel, and a share that is not there ────────
  do
    local path = vim.fs.normalize(vim.fn.tempname()) .. "-audit.txt"
    local res
    kit.create_on_missing({
      path = path,
      filetree = false,
      on_done = function(r)
        res = r
      end,
    })
    press("c")
    wait(function()
      return res ~= nil
    end)
    eq(res and res.action, "cancelled", "create_on_missing: c cancels")
    eq(uv.fs_stat(path), nil, "create_on_missing: and makes nothing")

    if not require("lib.nvim.cross.platform.is_windows")() then
      print("n/a  create_on_missing on a share: Windows only")
    else
      local asked, made, got = false, {}, nil
      local stat, mkdir = uv.fs_stat, uv.fs_mkdir
      kit.set_dialog_hook(function()
        asked = true
        return true, "Create"
      end)
      H.with_patched(uv, "fs_stat", function(p, ...)
        if tostring(p):find("audit-nohost", 1, true) then
          return nil
        end
        return stat(p, ...)
      end, function()
        H.with_patched(uv, "fs_mkdir", function(p, ...)
          if tostring(p):find("audit-nohost", 1, true) then
            made[#made + 1] = p
            return nil, "EPERM: stub"
          end
          return mkdir(p, ...)
        end, function()
          kit.create_on_missing({
            path = "//audit-nohost/share/dir/x.txt",
            on_done = function(r)
              got = r
            end,
          })
          wait(function()
            return got ~= nil
          end)
        end)
      end)
      kit.set_dialog_hook(nil)
      eq(got and got.action, "error", "create_on_missing: a share that is not there is an error")
      eq(asked, false, "create_on_missing: nothing is asked")
      eq(#made, 0, "create_on_missing: nothing is made")
    end
  end
end
