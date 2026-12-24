-- TESTS/system_info_spec.lua -- lib.nvim.system.info: the Linux probe under a translated `free`.

return function(H)
  local uname = vim.uv.os_uname().sysname
  if uname ~= "Linux" then
    print("n/a  the probe under test runs on Linux only")
    return
  end

  -- `free` translates the label the probe looks for ("Mem:" is "Speicher:" in German), so it has to be asked in
  -- English. A stand-in, because the translations are not installed everywhere.
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({
    "#!/bin/sh",
    'if [ "$LC_ALL" = C ]; then echo "Mem: 7,6G"; else echo "Speicher: 7,6G"; fi',
  }, dir .. "/free")
  vim.uv.fs_chmod(dir .. "/free", 493) -- 0755

  H.with_patched(vim.env, "PATH", dir .. ":" .. vim.env.PATH, function()
    local argv = require("lib.nvim.system.info").build_cmd({ prefer_fetch = false })
    local out = vim.system(argv, { text = true }):wait().stdout or ""
    local ram = out:match("RAM%s*: ([^\n]*)")
    H.eq(ram, "7,6G", "linux probe: the RAM line has a value in every language")
  end)
  vim.fn.delete(dir, "rf")
end
