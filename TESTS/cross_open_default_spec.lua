-- TESTS/cross_open_default_spec.lua -- cross.open_default: which launcher a URL and a path get on
-- Windows, on every machine but the workstation (cross_open_default_role_spec.lua). A URL must go to rundll32 url.dll,FileProtocolHandler (ShellExecute in-process): given
-- a URL with `?`, `&` or a `%xx` escape, explorer.exe opens the Documents folder in a hidden
-- window instead of the browser and exits 1 as on success (measured 2026-10-14).
---@diagnostic disable: missing-fields

return function(H)
  local eq, ok = H.eq, H.ok

  local run = require("lib.nvim.cross.run")
  local real_detached = run.run_detached
  local saved = {}
  local platform_modules = { "is_windows", "is_wsl", "is_macos" }
  for _, name in ipairs(platform_modules) do
    saved[name] = package.loaded["lib.nvim.cross.platform." .. name]
  end
  package.loaded["lib.nvim.cross.platform.is_windows"] = function()
    return true
  end
  package.loaded["lib.nvim.cross.platform.is_wsl"] = function()
    return false
  end
  package.loaded["lib.nvim.cross.platform.is_macos"] = function()
    return false
  end

  local captured
  ---The program that was started, without its folder (cross_open_default_role_spec.lua looks at that).
  local function program()
    return captured[1]:match("[^/\\]*$")
  end
  local role = vim.env.NVIM_MACHINE_ROLE
  vim.env.NVIM_MACHINE_ROLE = nil
  run.run_detached = function(argv)
    captured = argv
    return true
  end

  local okrun, err = pcall(function()
    local open_default = require("lib.nvim.cross.open_default")
    local URL = "https://example.com/a?b=1&c=%3F"

    ok(open_default(URL), "a URL is dispatched")
    eq(program(), "rundll32.exe", "windows: a URL goes to rundll32")
    eq(captured[2], "url.dll,FileProtocolHandler", "through the ShellExecute entry point")
    eq(captured[3], URL, "with the URL untouched: ?, & and %xx survive")
    eq(#captured, 3, "and nothing else")

    ok(open_default("www.example.com/x?y=1"), "a www. target is a URL too")
    eq(program(), "rundll32.exe", "and also goes to rundll32")

    -- Non-http schemes are handed over untouched, not mangled into a path.
    for _, uri in ipairs({
      "ssh://host/x",
      "mailto:a@b.de",
      "file:///C:/x.txt",
      "magnet:?xt=urn:btih:abc",
    }) do
      ok(open_default(uri), uri .. " is dispatched")
      eq(program(), "rundll32.exe", uri .. " goes to rundll32")
      eq(captured[3], uri, uri .. " arrives unchanged")
    end
    -- rundll32 reads the rest of its command line as the address.
    for _, os_name in ipairs({ "is_windows", "is_wsl" }) do
      for _, name in ipairs({ "is_windows", "is_wsl" }) do
        package.loaded["lib.nvim.cross.platform." .. name] = function()
          return name == os_name
        end
      end
      ok(open_default('https://example.com/?q="a b"&c=ü#d'), "a URL with quotes is dispatched")
      eq(captured[3], "https://example.com/?q=%22a b%22&c=ü#d", "a quote goes as %22")
      eq(#captured, 3, "still one argument")
      captured = nil
      for _, char in ipairs({ "\n", "\r", "\t", "\1", "\127" }) do
        local opened, why = open_default("https://example.com/a" .. char .. "b")
        eq(opened, false, "a control character is refused")
        ok(tostring(why):find("control character", 1, true), "with a message")
        eq(captured, nil, "and nothing is started")
      end
    end
    package.loaded["lib.nvim.cross.platform.is_windows"] = function()
      return true
    end
    package.loaded["lib.nvim.cross.platform.is_wsl"] = function()
      return false
    end

    -- A drive letter or a relative path is still a path.
    for _, path in ipairs({ "C:\\x", "C:/x/y.txt", "./rel.txt", "rel.txt" }) do
      ok(open_default(path), path .. " is dispatched")
      eq(program(), "rundll32.exe", path .. " goes to rundll32")
      ok(
        captured[3]:find("\\", 1, true) and not captured[3]:find("/", 1, true),
        path .. " stays a path"
      )
    end

    ok(open_default("C:/tmp/some file.pdf"), "a path is dispatched")
    eq(captured[2], "url.dll,FileProtocolHandler", "windows: a path goes to ShellExecute")
    ok(not captured[3]:find("/", 1, true), "absolute and backslashed")
    eq(#captured, 3, "three elements")

    -- A name is one argument and stays as it is; what no Windows name can hold is refused.
    for _, name in ipairs({ "a, b.pdf", "a,b & c.pdf", "50%20 #1.pdf", "ü;=(1).pdf" }) do
      ok(open_default("C:\\dir\\" .. name), name .. " is dispatched")
      eq(captured[3]:sub(-#name - 1), "\\" .. name, name .. " arrives unchanged")
      eq(#captured, 3, name .. " is one argument")
    end
    captured = nil
    for _, name in ipairs({ 'a"b.pdf', "a\nb.pdf", "a\1b.pdf" }) do
      local opened, why = open_default("C:\\dir\\" .. name)
      eq(opened, false, "refused: " .. vim.inspect(name))
      ok(type(why) == "string" and why ~= "", "with a message")
      eq(captured, nil, "and nothing is started")
    end

    -- `$NAME` and `%NAME%` in the name of an existing file are not variables; `~` is the home folder.
    local folder = vim.fn.tempname()
    vim.fn.mkdir(folder, "p")
    folder = vim.uv.fs_realpath(folder)
    vim.env.LIB_OD_SPEC = "expanded"
    local function win_spelling(path)
      return (path:gsub("/", "\\"))
    end
    local names = { "$LIB_OD_SPEC.md", "%LIB_OD_SPEC%.md", "${LIB_OD_SPEC}.md" }
    local spec_ok, spec_err = pcall(function()
      for _, name in ipairs(names) do
        vim.fn.writefile({ "x" }, folder .. "/" .. name)
        ok(open_default(folder .. "/" .. name), "windows: " .. name .. " is dispatched")
        eq(captured[3], win_spelling(folder .. "/" .. name), "windows: ... under its own name")
      end
      ok(open_default(folder .. "/$LIB_OD_SPEC/none.md"), "windows: no such file")
      eq(captured[3], win_spelling(folder .. "/expanded/none.md"), "windows: ... is still expanded")
      H.with_patched(vim.uv, "os_homedir", function()
        return folder
      end, function()
        ok(open_default("~/" .. names[1]), "windows: the file below ~ is dispatched")
        eq(captured[3], win_spelling(folder .. "/" .. names[1]), "windows: ... only ~ is resolved")
        ok(open_default("~/none.md"), "windows: a missing file below ~")
        eq(captured[3], win_spelling(folder .. "/none.md"), "windows: ... is resolved as before")
      end)
    end)
    vim.env.LIB_OD_SPEC = nil
    vim.fn.delete(folder, "rf")
    if not spec_ok then
      error(spec_err, 0)
    end

    -- opts.schemes: an allowlist per call; without it everything above stays as it was.
    local allow = { schemes = { "HTTPS", "mailto" } }
    captured = nil
    ok(open_default("https://example.com/x", allow), "an allowed scheme opens")
    eq(captured[3], "https://example.com/x", "and reaches the opener")
    ok(open_default("MAILTO:a@b.de", allow), "the scheme matches in any case")
    ok(open_default("www.example.com", allow), "a www. target counts as https")
    captured = nil
    local opened, why = open_default("ms-msdt:/id x", allow)
    eq(opened, false, "a scheme off the list is refused")
    eq(why, "URI scheme not allowed: ms-msdt", "and named")
    eq(captured, nil, "and nothing is started")
    opened = open_default("www.example.com", { schemes = { "mailto" } })
    eq(opened, false, "a www. target is refused without https on the list")
    opened = open_default("https://example.com", { schemes = {} })
    eq(opened, false, "an empty list allows no URL")
    ok(open_default("C:/x/y.txt", allow), "a path is not judged")
    ok(captured[3]:find("\\", 1, true), "and stays a path")
    captured = nil
    for _, bad in ipairs({ { "https", 1 }, { https = true }, "https", false }) do
      opened, why = open_default("https://example.com", { schemes = bad })
      eq(opened, false, "a value that is not a list fails closed: " .. vim.inspect(bad))
      eq(why, "opts.schemes must be a list of strings", "and says so")
    end
    eq(captured, nil, "a malformed list starts nothing")

    -- WSL: a URL still goes to rundll32
    package.loaded["lib.nvim.cross.platform.is_wsl"] = function()
      return true
    end
    ok(open_default(URL), "wsl: a URL is dispatched")
    eq(program(), "rundll32.exe", "wsl: a URL goes to rundll32")
    eq(captured[3], URL, "untouched")
    H.with_patched(require("lib.nvim.cross.fs.wslpath"), "to_win", function()
      return "\\\\wsl.localhost\\Distro\\srv\\a, b\\"
    end, function()
      ok(open_default("/srv/a, b/"), "wsl: a folder is dispatched")
      eq(program(), "rundll32.exe", "wsl: a path goes to rundll32")
      eq(
        captured[3],
        "\\\\wsl.localhost\\Distro\\srv\\a, b",
        "wsl: ... without a separator at the end"
      )
    end)

    -- Linux: `$` and `%` in a URL or in the name of an existing file are not variables.
    if vim.fn.has("win32") == 0 then
      for _, name in ipairs({ "is_windows", "is_wsl" }) do
        package.loaded["lib.nvim.cross.platform." .. name] = function()
          return false
        end
      end
      local dir = vim.fn.tempname()
      vim.fn.mkdir(dir, "p")
      vim.fn.writefile({ "#!/bin/sh" }, dir .. "/xdg-open")
      vim.uv.fs_chmod(dir .. "/xdg-open", 493) -- 0755
      local literal = dir .. "/$HOME.md"
      vim.fn.writefile({ "x" }, literal)
      H.with_patched(vim.env, "PATH", dir .. ":" .. vim.env.PATH, function()
        ok(open_default(literal), "linux: a file with $HOME in its name is dispatched")
        eq(captured[2], literal, "linux: ... under its own name")
        H.with_patched(vim.uv, "os_homedir", function()
          return dir
        end, function()
          ok(open_default("~/$HOME.md"), "linux: the same file below ~ is dispatched")
          eq(captured[2], literal, "linux: ... only ~ is resolved")
          H.with_patched(package.loaded, "lib.nvim.cross.platform.is_wsl", function()
            return true
          end, function()
            local wslpath = require("lib.nvim.cross.fs.wslpath")
            H.with_patched(wslpath, "to_win", function() end, function()
              ok(open_default("~/$HOME.md"), "wsl: a file without a Windows path is dispatched")
              eq(captured[1], "xdg-open", "wsl: ... to xdg-open")
              eq(captured[2], literal, "wsl: ... only ~ is resolved")
            end)
          end)
        end)
        ok(open_default("https://example.com/?q=$HOME"), "linux: a URL is dispatched")
        eq(captured[2], "https://example.com/?q=$HOME", "linux: ... untouched")
        ok(open_default("$HOME/none.md"), "linux: a variable is still expanded")
        eq(captured[2], vim.env.HOME .. "/none.md", "linux: ... to its value")
        require("lib.nvim.cross.reveal_in_fm")(literal, { command = "fm" })
        eq(captured[2], literal, "reveal_in_fm: the same file under its own name")
      end)
      vim.fn.delete(dir, "rf")
    end
  end)

  run.run_detached = real_detached
  vim.env.NVIM_MACHINE_ROLE = role
  -- Iterate the names, not `pairs(saved)`: a module that was not loaded before has no entry in
  -- `saved`, so `pairs` skipped it and the mock (is_windows/is_wsl = true) leaked into every
  -- later spec of the run.
  for _, name in ipairs(platform_modules) do
    package.loaded["lib.nvim.cross.platform." .. name] = saved[name]
  end
  if not okrun then
    error(err, 0)
  end
  for _, name in ipairs(platform_modules) do
    eq(
      package.loaded["lib.nvim.cross.platform." .. name],
      saved[name],
      name .. " is restored, not left mocked for later specs"
    )
  end
end
