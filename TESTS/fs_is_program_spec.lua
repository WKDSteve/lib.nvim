-- TESTS/fs_is_program_spec.lua -- fs.open.is_program: which files the system's handler would run, and which `file:`
-- links of a document are therefore not opened. The platform is replaced; nothing is started.

return function(H)
  local eq, ok = H.eq, H.ok
  local is_program = require("lib.nvim.fs.open.is_program")

  ---Run `fn` as on `os_name` ("windows"|"wsl"|"linux").
  local function on(os_name, fn)
    H.with_patched(package.loaded, "lib.nvim.cross.platform.is_windows", function()
      return os_name == "windows"
    end, function()
      H.with_patched(package.loaded, "lib.nvim.cross.platform.is_wsl", function()
        return os_name == "wsl"
      end, fn)
    end)
  end

  local PROGRAM, REMOTE = "names a program", "names another computer"

  -- on every system by name
  for _, os_name in ipairs({ "windows", "wsl", "linux" }) do
    on(os_name, function()
      for _, link in ipairs({
        "file:///C:/dir/a.exe",
        "FILE:///C:/dir/a.BAT",
        "file:/C:/dir/a.lnk",
        "file:C:/dir/a.url",
        "file://localhost/C:/dir/a.hta",
        " file:///C:/dir/a.msc",
        "url:file:///C:/dir/a.reg",
        "file:///C:/dir/a%2Escr",
        "file:///C:/dir/a%252Eps1",
        "file:///C:/dir/a.exe.",
        "file:///C:/dir/a.exe%20",
        "file:///C:/dir/a.exe/",
        "file:///C:/dir/a.exe/b/..",
        "file:///C:/dir/a.cmd?x=1#y",
        "file:///C:/dir/a#b.exe",
        "file:///usr/share/applications/x.desktop",
        "file:///Applications/X.app",
      }) do
        eq(is_program.link(link), PROGRAM, os_name .. ": " .. link)
      end
      for _, link in ipairs({ "file://server/share/a.txt", "FILE://10.0.0.1/a.pdf" }) do
        eq(is_program.link(link), REMOTE, os_name .. ": " .. link)
      end
      eq(is_program.link("file:///C:/dir/a.exe%00.txt"), "contains a control character", os_name)
      for _, link in ipairs({
        "file:///C:/dir/a.html",
        "file:///C:/dir/a.exe.html",
        "file:///C:/dir/",
        "file://C:/dir/ü (1).pdf",
        "file:///C:/dir/a%20b.pdf#page=2",
        "https://example.com/a.exe",
        "mailto:a@example.com",
        "C:/dir/a.exe",
        "",
      }) do
        eq(is_program.link(link), nil, os_name .. ": " .. link)
      end
    end)
  end

  -- a share, however it is written, and what only Windows runs
  for _, os_name in ipairs({ "windows", "wsl" }) do
    on(os_name, function()
      for _, link in ipairs({
        "file:////server/share/a.txt",
        "file:\\\\server\\share\\a.txt",
        "file:///\\\\server\\share\\a.txt",
        "file:///%5C%5Cserver/share/a.txt",
        "file://localhost//server/a.txt",
      }) do
        eq(is_program.link(link), REMOTE, os_name .. ": " .. link)
      end
      -- a device path can lead to a share: every spelling is refused, and none is looked up
      local looked = {}
      H.with_patched(vim.uv, "fs_stat", function(path)
        -- a form that is still escaped is an ordinary name below the working directory
        local start = path:gsub("\\", "/")
        if start:find("^//") or start:find("^/%?%?/") then
          looked[#looked + 1] = path
        end
      end, function()
        for _, prefix in ipairs({ "//?/", "//./", "/??/" }) do
          for _, rest in ipairs({ "UNC/server/share/a.txt", "C:/dir/a.txt" }) do
            local path = prefix .. rest
            local escaped = path:gsub("%?", "%%3F")
            local all = path:gsub("[/?]", { ["/"] = "%2F", ["?"] = "%3F" })
            for _, link in ipairs({
              "file://" .. path,
              "file://localhost" .. path,
              "file:" .. path:gsub("/", "\\"),
              "file://" .. escaped,
              "file:" .. escaped,
              "file:" .. all,
              "file:" .. all:gsub("%%2F", "%%5C"),
              "file:" .. all:gsub("%%", "%%25"),
              "url:FILE://" .. escaped,
            }) do
              eq(is_program.link(link), REMOTE, os_name .. ": " .. link)
            end
          end
        end
      end)
      eq(table.concat(looked, " "), "", os_name .. ": no device path is looked up")
      eq(is_program.link("file:///C:/%3F%3F/a.txt"), nil, os_name .. ": only at the start")
      eq(is_program.link("file:///C:/dir/a.py"), PROGRAM, os_name .. ": a script Windows runs")
      for ext in ("appinstaller chm diagpkg msix msu pyw settingcontent-ms wsb"):gmatch("%S+") do
        eq(is_program.link("file:///C:/dir/a." .. ext), PROGRAM, os_name .. ": " .. ext)
      end
      eq(is_program.link("file:///C:/dir/a.exe:s"), PROGRAM, os_name .. ": a stream of a program")
    end)
  end
  on("linux", function()
    eq(is_program.link("file:////srv/a.txt"), nil, "linux: a doubled slash is no share")
    eq(is_program.link("file:///srv/none.py"), nil, "linux: a source file")
    eq(is_program.link("file:///%3F%3F/a.txt"), nil, "linux: a folder of that name")
  end)
  H.with_patched(vim.env, "PATHEXT", ".COM;.EXE;.ZZQ", function()
    on("windows", function()
      ok(is_program.path("C:\\dir\\a.zzq"), "windows: PATHEXT counts")
    end)
    on("linux", function()
      ok(not is_program.path("/srv/a.zzq"), "linux: PATHEXT does not")
    end)
  end)

  -- by file: the executable bit, on a regular file only
  if vim.fn.has("win32") == 0 then
    local dir = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/is_program"
    vim.fn.mkdir(dir .. "/folder.com", "p")
    vim.fn.writefile({ "x" }, dir .. "/notes")
    vim.fn.writefile({ "x" }, dir .. "/run me")
    vim.uv.fs_chmod(dir .. "/run me", 493) -- 0755
    vim.uv.fs_symlink(dir .. "/run me", dir .. "/link.txt")
    local done, err = pcall(function()
      on("linux", function()
        eq(is_program.link("file://" .. dir .. "/run%20me"), PROGRAM, "an executable file")
        eq(is_program.link("file://" .. dir .. "/link.txt"), PROGRAM, "a symlink to one")
        eq(is_program.link("file://" .. dir .. "/notes"), nil, "a plain file")
        -- a drive on which every file has the bit
        for name, want in pairs({
          ["a.pdf"] = false,
          ["a.PNG"] = false,
          ["a.mp3"] = false,
          ["a.mkv"] = false,
          ["a.pdf.sh"] = true,
          ["a.desktop"] = true,
          ["a.exe"] = true,
          ["pdf"] = true,
        }) do
          vim.fn.writefile({ "x" }, dir .. "/" .. name)
          vim.uv.fs_chmod(dir .. "/" .. name, 493)
          eq(is_program.path(dir .. "/" .. name), want, "every file has the bit: " .. name)
        end
        vim.uv.fs_symlink(dir .. "/a.pdf", dir .. "/b.pdf")
        eq(is_program.path(dir .. "/b.pdf"), false, "a document that leads to a document")
        eq(is_program.link("file://" .. dir), nil, "a folder")
        eq(is_program.link("file://" .. dir .. "/folder.com"), nil, "a folder named like a program")
      end)
      on("wsl", function()
        eq(is_program.link("file://" .. dir .. "/run%20me"), nil, "wsl: the bit says nothing")
      end)
    end)
    vim.fn.delete(dir, "rf")
    if not done then
      error(err, 0)
    end
  end
end
