-- TESTS/cross_reveal_cwd_spec.lua -- on native Windows cross.reveal_in_fm starts PowerShell by its full path, taken
-- from an absolute folder of $PATH: for a bare name the current directory (the opened project) would come first.
-- Nothing is started and no program is faked on disk: the file system answers through a stand-in.

return function(H)
  local eq, ok = H.eq, H.ok
  local reveal = require("lib.nvim.cross.reveal_in_fm")
  local executable = require("lib.nvim.cross.executable")
  local uv = vim.uv or vim.loop
  local file = vim.fn.tempname() .. ".txt"
  vim.fn.writefile({ "x" }, file)

  local real_lstat = uv.fs_lstat
  local asked = {}
  local function lstat(path)
    if path:find("%.exe$") then
      asked[#asked + 1] = path
      return { type = "file" }
    end
    return real_lstat(path)
  end

  local argv
  local saved_path = vim.env.PATH
  local loaded = package.loaded
  H.with_patched(loaded, "lib.nvim.cross.platform.is_windows", function()
    return true
  end, function()
    H.with_patched(loaded, "lib.nvim.cross.platform.is_wsl", function()
      return false
    end, function()
      H.with_patched(uv, "fs_lstat", lstat, function()
        H.with_patched(vim.fn, "executable", function()
          return 1
        end, function()
          H.with_patched(vim, "system", function(cmd)
            argv = cmd
            return {}
          end, function()
            vim.env.PATH = [[.;;tools;"D:\quoted dir\";C:\real]]
            ok(reveal(file), "reveal")
            eq(argv[1], [[D:\quoted dir\pwsh.exe]], "the first absolute folder, quotes dropped")
            eq(executable.on_search_path("pwsh"), [[D:\quoted dir\pwsh.exe]], "the helper")
            vim.env.PATH = [[.;bin;..\x]]
            eq(executable.on_search_path("pwsh"), nil, "only relative folders: nothing")
          end)
        end)
      end)
    end)
  end)
  vim.env.PATH = saved_path
  for _, path in ipairs(asked) do
    ok(path:find([[^%a:\]]), "never looked up relatively: " .. path)
  end

  local here = debug.getinfo(reveal, "S").source:sub(2)
  local script = table.concat(vim.fn.readfile(vim.fs.dirname(here) .. "/win_reveal.ps1"), "\n")
  ok(not script:find("-FilePath 'explorer.exe'", 1, true), "the script starts no bare explorer.exe")
  vim.fn.delete(file)
end
