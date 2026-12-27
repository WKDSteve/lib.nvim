-- A start that fails names the program, not the unreachable path lib.nvim puts before a program it does not find,
-- and the runners work with a stand-in of `lib.nvim.cross.executable` that only knows `path`/`exists`.
--

return function(H)
  local eq = H.eq

  local plain = require("lib.nvim.cross.executable.plain")
  local argv0 = require("lib.nvim.cross.executable").argv0

  local missing = "lib-nvim-no-such-program"
  eq(
    plain(("ENOENT (cmd): '%s'"):format(argv0(missing))),
    ("ENOENT (cmd): '%s'"):format(missing),
    "plain"
  )

  local ok, err = require("lib.nvim.cross.run_argv").run_blocking({ missing })
  eq(ok, false, "a missing program fails")
  assert(
    tostring(err):find(missing, 1, true) or tostring(err):find("ENOENT", 1, true),
    tostring(err)
  )
  assert(not tostring(err):find("not on PATH", 1, true), tostring(err))

  local saved = package.loaded["lib.nvim.cross.executable"]
  package.loaded["lib.nvim.cross.executable"] = { path = function() end, exists = function() end }
  package.loaded["lib.nvim.cross.run_argv"] = nil
  package.loaded["lib.nvim.cross.batch_argv"] = nil
  local ran = { require("lib.nvim.cross.run_argv").run_blocking({ vim.v.progpath, "--version" }) }
  eq(ran[1], true, "run_argv with a stand-in")
  local batch_ok, batch_err =
    pcall(require("lib.nvim.cross.batch_argv").check, { vim.v.progpath, "--version" })
  assert(batch_ok, "batch_argv with a stand-in: " .. tostring(batch_err))
  package.loaded["lib.nvim.cross.executable"] = saved
  package.loaded["lib.nvim.cross.run_argv"] = nil
  package.loaded["lib.nvim.cross.batch_argv"] = nil
end
