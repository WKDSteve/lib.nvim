-- TESTS/copy_html_to_clipboard_spec.lua — lib.nvim.cross.copy_html_to_clipboard
--
-- `plan`, `system_opts` and `cf_html` are pure, so every platform's choice is checked here on whichever one runs
-- the suite; `copy` is checked only for the refusals that happen before any tool is started.

return function(H)
  local clip = require("lib.nvim.cross.copy_html_to_clipboard")

  local function platform(over)
    local p = {
      windows = false,
      wsl = false,
      macos = false,
      linux = false,
      wayland = false,
      x11 = false,
      has = function()
        return true
      end,
    }
    for k, v in pairs(over or {}) do
      p[k] = v
    end
    return p
  end

  local function only(...)
    local set = {}
    for _, bin in ipairs({ ... }) do
      set[bin] = true
    end
    return function(bin)
      return set[bin] == true
    end
  end

  -- Text that would break or hijack any script it were spliced into.
  local hostile_html = "<p>it's $(rm -rf ~); `x` ’quote’ Grüße</p>"
  local hostile_text = "it's $(rm -rf ~); `x` ’quote’ Grüße"

  -- native Windows ------------------------------------------------------------
  do
    local plan = clip.plan(platform({ windows = true, has = only("powershell.exe", "pwsh") }))
    H.eq(plan.argv[1], "powershell.exe", "windows: prefers powershell.exe")
    H.ok(
      vim.tbl_contains(plan.argv, "-STA"),
      "windows: runs -STA (the WinForms clipboard needs it)"
    )
    H.ok(not vim.tbl_contains(plan.argv, "-EncodedCommand"), "windows: no encoded command")
    H.eq(plan.input, "json", "windows: reads the JSON object on stdin")
    H.eq(plan.text, true, "windows: the plain text goes along")

    plan = clip.plan(platform({ windows = true, has = only("pwsh") }))
    H.eq(plan.argv[1], "pwsh", "windows: falls back to pwsh")

    local none, err = clip.plan(platform({ windows = true, has = only() }))
    H.eq(none, nil, "windows: no PowerShell, no plan")
    H.ok(err:find("powershell", 1, true) ~= nil, "windows: and says which tool is missing")
  end

  -- WSL -----------------------------------------------------------------------
  do
    local plan = clip.plan(platform({ wsl = true, has = only("powershell.exe") }))
    H.eq(plan.argv[1], "powershell.exe", "wsl: goes through powershell.exe")
    H.eq(plan.input, "json", "wsl: the same JSON object")

    local none = clip.plan(platform({ wsl = true, has = only("pwsh") }))
    H.eq(none, nil, "wsl: without powershell.exe, no plan")
  end

  -- macOS ---------------------------------------------------------------------
  do
    local none, err = clip.plan(platform({ macos = true }))
    H.eq(none, nil, "macos: no plan")
    H.ok(err:find("macOS", 1, true) ~= nil, "macos: and says it is macOS that cannot")
  end

  -- Linux ---------------------------------------------------------------------
  do
    local plan = clip.plan(platform({ linux = true, wayland = true, x11 = true }))
    H.eq(plan.argv[1], "wl-copy", "linux: Wayland first when both are there")
    H.ok(vim.tbl_contains(plan.argv, "text/html"), "linux: wl-copy is told the type")
    H.eq(plan.input, "html", "linux: the HTML on stdin")
    H.eq(plan.text, false, "linux: one target, no plain text")

    plan = clip.plan(platform({ linux = true, x11 = true }))
    H.eq(plan.argv[1], "xclip", "linux: xclip under X11")
    H.ok(vim.tbl_contains(plan.argv, "text/html"), "linux: xclip is told the type")

    plan = clip.plan(platform({ linux = true, wayland = true, has = only("xclip") }))
    H.eq(plan.argv[1], "xclip", "linux: falls back to whatever is on PATH")

    local none, err = clip.plan(platform({ linux = true, x11 = true, has = only("xsel") }))
    H.eq(none, nil, "linux: xsel cannot announce a type, so no plan")
    H.ok(err:find("xclip", 1, true) ~= nil, "linux: and says what to install")
  end

  -- nothing at all ------------------------------------------------------------
  H.eq(clip.plan(platform()), nil, "unknown platform: no plan")

  -- system_opts: what goes on stdin, and no pipes for a forking tool ------------
  do
    local win = clip.plan(platform({ windows = true }))
    local opts = clip.system_opts(win, hostile_html, hostile_text)
    local payload = vim.json.decode(opts.stdin)
    H.eq(vim.base64.decode(payload.text), hostile_text, "system_opts: the text travels as base64")
    H.eq(
      vim.base64.decode(payload.html),
      clip.cf_html(hostile_html),
      "system_opts: the HTML travels as base64, in its Windows wrapper"
    )
    H.ok(not opts.stdin:find("rm -rf", 1, true), "system_opts: no text in the clear on stdin")
    for _, a in ipairs(win.argv) do
      H.ok(not a:find("rm -rf", 1, true), "windows: no text in the command line")
    end
    H.eq(opts.stdout, nil, "system_opts: PowerShell keeps its pipes")
    H.eq(opts.stderr, nil, "system_opts: so its error message reaches err")

    opts = clip.system_opts(win, "<p>x</p>", nil)
    H.eq(
      vim.base64.decode(vim.json.decode(opts.stdin).text),
      "",
      "system_opts: no text, an empty one"
    )

    local xclip = clip.plan(platform({ linux = true, x11 = true }))
    opts = clip.system_opts(xclip, hostile_html, hostile_text)
    H.eq(opts.stdin, hostile_html, "system_opts: xclip reads the bare HTML")
    H.eq(opts.stdout, false, "system_opts: xclip forks, so no stdout pipe")
    H.eq(opts.stderr, false, "system_opts: and no stderr pipe")
  end

  -- the Windows script ---------------------------------------------------------
  do
    local script = clip._windows_script
    -- A string is stored in the ANSI code page: every umlaut reached the target as an invalid UTF-8 sequence.
    H.ok(
      script:find("System.IO.MemoryStream", 1, true) ~= nil,
      "script: the HTML goes in as a byte stream"
    )
    H.ok(
      script:find("UTF8.GetString([Convert]::FromBase64String($j.html))", 1, true) == nil,
      "script: never as a string"
    )
    H.ok(script:find("if ($t -ne '')", 1, true) ~= nil, "script: no SetText for an empty text")
  end

  -- cf_html -------------------------------------------------------------------
  do
    local fragment = '<p>Grüße <a href="https://e.com">ä</a></p>'
    local out = clip.cf_html(fragment)
    local start_html = tonumber(out:match("StartHTML:(%d+)"))
    local end_html = tonumber(out:match("EndHTML:(%d+)"))
    local start_frag = tonumber(out:match("StartFragment:(%d+)"))
    local end_frag = tonumber(out:match("EndFragment:(%d+)"))
    H.eq(out:sub(start_html + 1, start_html + 6), "<html>", "cf_html: StartHTML points at the page")
    H.eq(out:sub(start_frag + 1, end_frag), fragment, "cf_html: the fragment, counted in bytes")
    H.eq(end_html, #out, "cf_html: EndHTML is the end")
  end

  -- copy(): refusals before any tool starts -----------------------------------
  do
    local got
    clip("", "x", function(ok, err)
      got = { ok = ok, err = err }
    end)
    vim.wait(1000, function()
      return got ~= nil
    end)
    H.ok(got and got.ok == false, "copy: empty HTML is refused")
    H.ok(got and tostring(got.err):find("no HTML", 1, true) ~= nil, "copy: and says so")
  end
end
