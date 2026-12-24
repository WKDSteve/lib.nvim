-- TESTS/copy_to_clipboard_spec.lua — lib.nvim.cross.copy_to_clipboard
--
-- The regression this exists for: `pcall(vim.fn.setreg, "+", text)` was
-- treated as "clipboard write succeeded". `setreg("+", ...)` never raises
-- when there is no clipboard provider -- it just silently does nothing --
-- so the function reported success on every machine with no provider and
-- no external tool on PATH, which includes this CI runner and any bare
-- Linux session with no `xclip`/`xsel`/`wl-copy` and no `g:clipboard`.
--
-- The fix is verified here by round-tripping through the register the
-- function itself uses, not by asserting a real system clipboard changed
-- (this suite must pass on exactly the kind of provider-less runner the
-- bug was invisible on).

return function(H)
  local copy = require("lib.nvim.cross.copy_to_clipboard")

  -- --------------------------------------------------- accurate by construction
  --
  -- Whatever this returns `true`, the `+` register must actually hold the
  -- text afterward -- that is the property the fix adds, and it holds
  -- regardless of which branch (native register vs. an OS tool) got there.
  do
    vim.fn.setreg("+", "")
    local marker = "lib_spec_copy_to_clipboard_marker_" .. tostring(vim.uv.hrtime())
    local ok = copy(marker)

    if ok then
      H.eq(vim.fn.getreg("+"), marker, "a reported success actually put the text on the register")
    else
      -- No provider AND no external tool on this machine -- the correct
      -- outcome the old code could not report. Not a skip: it is the
      -- behaviour under test on a runner shaped exactly like this.
      H.ok(true, "no clipboard mechanism available -- copy() correctly reported failure")
    end
  end

  -- --------------------------------------------------------- never claims
  -- success while leaving the register holding something else entirely
  do
    vim.fn.setreg("+", "unrelated-previous-content")
    local marker = "lib_spec_copy_to_clipboard_marker_2"
    local ok = copy(marker)
    if ok then
      H.eq(vim.fn.getreg("+"), marker, "success means the NEW text is there, not the old one")
    end
  end

  -- ------------------------------------------------------- a fresh string
  -- every call, not a frozen close-over from the first invocation
  do
    vim.fn.setreg("+", "")
    local a = copy("lib_spec_copy_to_clipboard_marker_a")
    local b = copy("lib_spec_copy_to_clipboard_marker_b")
    if a and b then
      H.eq(vim.fn.getreg("+"), "lib_spec_copy_to_clipboard_marker_b", "the second call's text wins")
    end
  end

  -- ------------------------------------------------------ without a provider
  --
  -- Every access to `+` or `*` prints "clipboard: No provider" there, and two
  -- such lines ask for <CR>: nobody may touch them. `has("clipboard")` is the
  -- stand-in here; no tool is started and no clipboard is written.
  do
    local core = require("lib.nvim.core")
    local real = { has = vim.fn.has, setreg = vim.fn.setreg, getreg = vim.fn.getreg }

    --- Run `fn(touched, regs)` with a `+` that belongs to nobody (`provider` =
    --- 0) or to a stand-in provider that takes the text (1) or refuses it (2).
    ---@param provider 0|1|2
    ---@param tools boolean a program is on PATH (it always fails)
    ---@param fn fun(touched: string[], regs: table<string, string>)
    local function scene(provider, tools, fn)
      local touched, regs = {}, {}
      local function clip(r)
        return r == "+" or r == "*"
      end
      H.with_patched(vim.fn, "has", function(what)
        if what == "clipboard" then
          return provider == 0 and 0 or 1
        end
        return real.has(what)
      end, function()
        H.with_patched(vim.fn, "setreg", function(r, text, ...)
          if not clip(r) then
            return real.setreg(r, text, ...)
          end
          touched[#touched + 1] = "set " .. r
          if provider == 1 then
            regs[r] = text
          end
          return 0
        end, function()
          H.with_patched(vim.fn, "getreg", function(r, ...)
            if not clip(r) then
              return real.getreg(r, ...)
            end
            touched[#touched + 1] = "get " .. r
            return regs[r] or ""
          end, function()
            H.with_patched(core, "has_exec", function()
              return tools
            end, function()
              H.with_patched(vim, "system", function(_, _, on_exit)
                local res = { code = 1 }
                if on_exit then
                  on_exit(res)
                end
                return {
                  wait = function()
                    return res
                  end,
                }
              end, function()
                fn(touched, regs)
              end)
            end)
          end)
        end)
      end)
    end

    ---@return boolean|nil ok, string|nil err
    local function copy_async(text)
      local answer
      copy(text, function(...)
        answer = { ... }
      end)
      vim.wait(2000, function()
        return answer ~= nil
      end, 5)
      H.ok(answer ~= nil, "on_done was called")
      return answer[1], answer[2]
    end

    for name, run in pairs({ blocking = copy, async = copy_async }) do
      scene(0, false, function(touched)
        local ok, err = run("text")
        H.eq(table.concat(touched, ", "), "", name .. ": the clipboard registers are left alone")
        H.eq(ok, false, name .. ": and the copy did not take")
        H.ok(tostring(err):find("no clipboard provider", 1, true), name .. ": the reason is named")
      end)
      scene(0, true, function(touched)
        local ok, err = run("text")
        H.eq(table.concat(touched, ", "), "", name .. ": also with a program to fall back on")
        H.eq(ok, false, name .. ": which failed")
        H.ok(tostring(err):find("failed: ", 1, true), name .. ": the reason names it")
      end)
      -- A provider (g:clipboard, tmux, OSC 52, ...) is used as before.
      scene(1, true, function(_, regs)
        local ok, err = run("text")
        H.eq(ok, true, name .. ": the provider takes the text")
        H.eq(err, nil, name .. ": no reason with a success")
        H.eq(regs["+"], "text", name .. ": it holds it")
      end)
      scene(2, false, function(touched)
        local ok, err = run("text")
        H.eq(table.concat(touched, ", "), "set +, get +", name .. ": a provider is asked")
        H.eq(ok, false, name .. ": one that refuses is a failure")
        H.ok(tostring(err):find("did not take the text", 1, true), name .. ": and named")
      end)
    end

    scene(0, false, function()
      local ok, err = require("lib.nvim.harvest.sink").clipboard("text")
      H.eq(ok, false)
      H.ok(tostring(err):find("no clipboard provider", 1, true), "the sink passes the reason on")
    end)
  end
end
