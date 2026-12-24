-- TESTS/cross_reveal_bundle_spec.lua -- cross.reveal_in_fm on macOS: a bundle is shown, not started. The platform and the
-- spawn are replaced; nothing is started.

return function(H)
  local reveal = require("lib.nvim.cross.reveal_in_fm")
  local run = require("lib.nvim.cross.run")
  local dir = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(dir .. "/Tool.app/Contents", "p")
  vim.fn.mkdir(dir .. "/folder", "p")
  vim.fn.writefile({ "x" }, dir .. "/Tool.app/file.txt")

  local saved, seen = {}, nil
  for _, name in ipairs({ "is_windows", "is_wsl", "is_macos" }) do
    local module = "lib.nvim.cross.platform." .. name
    saved[module] = package.loaded[module] or false
    package.loaded[module] = function()
      return name == "is_macos"
    end
  end
  local done, err = pcall(function()
    H.with_patched(run, "run_detached", function(cmd)
      seen = table.concat(cmd, " ")
      return true
    end, function()
      local app = dir .. "/Tool.app"
      for _, case in ipairs({
        { app, true, "open -R " .. app, "a bundle" },
        { app, false, "open -R " .. app, "a bundle, without selecting" },
        { app .. "/file.txt", false, "open -R " .. app, "the folder of a file is one" },
        { app .. "/file.txt", true, "open -R " .. app .. "/file.txt", "a file in it" },
        { app .. "/Contents", true, "open " .. app .. "/Contents", "a folder in it" },
        { dir .. "/folder", true, "open " .. dir .. "/folder", "an ordinary folder" },
      }) do
        reveal(case[1], { reveal = case[2] })
        H.eq(seen, case[3], case[4])
      end
    end)
  end)
  for module, value in pairs(saved) do
    package.loaded[module] = value or nil
  end
  vim.fn.delete(dir, "rf")
  if not done then
    error(err, 0)
  end
end
