-- TESTS/cross_reveal_explorer_spec.lua -- cross.reveal_in_fm on Windows and WSL without PowerShell: what explorer.exe
-- is handed. The platform, the lookup of programs and the spawns are replaced; nothing is started.

return function(H)
  local ok = H.ok
  local function eq(got, want, message)
    H.eq(vim.inspect(got), vim.inspect(want), message)
  end
  local explorer = require("lib.nvim.cross.reveal_in_fm.explorer")

  eq(
    explorer.select_args("C:\\dir\\a.txt"),
    { '/select,"C:\\dir\\a.txt"' },
    "quotes around the path only"
  )
  eq(
    explorer.select_args("E:/a, b/c, d.txt"),
    { '/select,"E:\\a, b\\c, d.txt"' },
    "commas, separators"
  )
  eq(
    explorer.select_args("\\\\host\\share\\ü %1 & (1).txt"),
    { '/select,"\\\\host\\share\\ü %1 & (1).txt"' }
  )
  for _, bad in ipairs({ 'C:\\a"b.txt', "C:\\a\nb.txt", "C:\\a\1b.txt" }) do
    local args, why = explorer.select_args(bad)
    eq(args, nil, "refused: " .. vim.inspect(bad))
    ok(type(why) == "string" and why ~= "", "with a message")
  end

  local run = require("lib.nvim.cross.run")
  local reveal = require("lib.nvim.cross.reveal_in_fm")
  local dir = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ":h")) .. "/a, b"
  vim.fn.mkdir(dir, "p")
  local file, plain = dir .. "/c, d.txt", vim.fs.dirname(dir) .. "/plain.txt"
  vim.fn.writefile({ "x" }, file)
  vim.fn.writefile({ "x" }, plain)

  ---What `reveal(target)` starts as on `os_name` ("windows"|"wsl"), without PowerShell.
  local function started(os_name, target)
    local spawned, argv = {}, {}
    local function platform(name)
      return function()
        return name == os_name
      end
    end
    H.with_patched(
      package.loaded,
      "lib.nvim.cross.platform.is_windows",
      platform("windows"),
      function()
        H.with_patched(package.loaded, "lib.nvim.cross.platform.is_wsl", platform("wsl"), function()
          H.with_patched(vim.fn, "executable", function()
            return 0
          end, function()
            H.with_patched(require("lib.nvim.cross.fs.wslpath"), "to_win", function(path)
              return "W:" .. path:gsub("/", "\\")
            end, function()
              H.with_patched(run, "run_detached", function(cmd)
                argv[#argv + 1] = cmd
                return true
              end, function()
                H.with_patched(vim.uv, "spawn", function(program, opts)
                  spawned[#spawned + 1] = { program, opts.args, opts.verbatim }
                  return { unref = function() end }
                end, function()
                  ok(reveal(target), os_name .. ": " .. target)
                end)
              end)
            end)
          end)
        end)
      end
    )
    return spawned, argv
  end

  local done, err = pcall(function()
    local function win(path)
      return (path:gsub("/", "\\"))
    end
    local spawned, argv = started("windows", file)
    eq(
      spawned,
      { { "explorer.exe", { '/select,"' .. win(file) .. '"' }, true } },
      "windows: a file"
    )
    eq(argv, {}, "windows: not through an argv list")
    spawned, argv = started("windows", dir)
    eq(spawned, { { "explorer.exe", { '"' .. win(dir) .. '"' }, true } }, "windows: a folder")
    eq(argv, {}, "windows: a folder, not through an argv list")
    H.with_patched(vim.uv, "spawn", function(_, opts)
      spawned = opts.args
      return { unref = function() end }
    end, function()
      for path, want in pairs({
        ["C:\\a,b"] = '"C:\\a,b"',
        ["C:/a,b/"] = '"C:\\a,b"',
        ["C:\\"] = "C:\\",
        ["\\\\srv\\share\\a,b"] = '"\\\\srv\\share\\a,b"',
      }) do
        eq(explorer.open(path), true)
        eq(spawned, { want }, "a folder: " .. path)
      end
      eq(explorer.open('C:\\a"b'), false, "a quote is refused")
    end)

    spawned, argv = started("wsl", file)
    eq(spawned, {}, "wsl: the command line is not ours")
    eq(argv, { { "explorer.exe", "W:" .. win(dir) } }, "wsl: a comma: the folder")
    argv = select(2, started("wsl", plain))
    eq(argv, { { "explorer.exe", "/select,W:" .. win(plain) } }, "wsl: otherwise the file")
  end)
  vim.fn.delete(dir, "rf")
  vim.fn.delete(plain)
  if not done then
    error(err, 0)
  end
end
