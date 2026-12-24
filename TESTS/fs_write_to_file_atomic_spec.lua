-- TESTS/fs_write_to_file_atomic_spec.lua -- lib.nvim.fs.write.to_file: a failed write leaves the old file.
-- A full disk is played by the file size limit of a child process (`ulimit -f`).

return function(H)
  local ok, eq = H.ok, H.eq
  local uv = vim.uv or vim.loop
  local write = require("lib.nvim.fs.write.to_file")
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")

  local function read(path)
    local f = io.open(path, "rb")
    if not f then
      return nil
    end
    local text = f:read("*a")
    f:close()
    return text
  end

  ---The names in `dir` that begin with `prefix`.
  local function names(prefix)
    return #vim.fn.glob(dir .. "/" .. prefix .. "*", false, true)
  end

  local plain = dir .. "/plain.txt"
  ok(write(plain, "a\r\nb"), "writes a new file")
  eq(read(plain), "a\r\nb\n", "bytes as given, plus the final newline")
  ok(write(plain, ""), "writes an empty file")
  eq(read(plain), "", "an empty text stays empty")
  eq(names("plain.txt"), 1, "no temp file is left")

  -- Windows refuses to replace a file that is open somewhere (another Neovim reading it); the text must arrive all the same
  local reader = assert(io.open(plain, "rb"))
  local held = write(plain, "while it is read")
  reader:close()
  ok(held, "writes a file another reader holds open")
  eq(read(plain), "while it is read\n", "with the new text")
  eq(names("plain.txt"), 1, "and leaves no temp file")

  if vim.fn.has("win32") == 1 then
    H.skipped("fs.write.to_file atomic", "ulimit, modes and hard links are POSIX")
    vim.fn.delete(dir, "rf")
    return
  end

  -- the disk is full: 4 KiB fit, 64 KiB do not
  local state = dir .. "/state.json"
  ok(write(state, "old state"), "the first state")
  local script = dir .. "/child.lua"
  local lib = vim.fn.fnamemodify(
    vim.api.nvim_get_runtime_file("lua/lib/nvim/fs/write/to_file/init.lua", false)[1],
    ":p"
  )
  local root = lib:gsub("/lua/lib/nvim/fs/write/to_file/init%.lua$", "")
  local f = assert(io.open(script, "wb"))
  f:write(([[
    vim.opt.rtp:prepend(%q)
    local ok = require("lib.nvim.fs.write.to_file")(%q, ("x"):rep(65536))
    io.stdout:write(ok and "written" or "refused")
    os.exit(0)
  ]]):format(root, state))
  f:close()
  local res = vim
    .system({
      "sh",
      "-c",
      'trap "" XFSZ; ulimit -f 8; exec "$0" -n -i NONE --headless -u NONE -l "$1"',
      vim.v.progpath,
      script,
    }, { text = true })
    :wait(20000)
  eq(res.stdout, "refused", "the failed write is reported")
  eq(read(state), "old state\n", "the old state is still there")
  eq(names("state.json"), 1, "no half temp file beside it")

  -- what a rename would change stays as it was
  assert(uv.fs_chmod(state, 384)) -- 0600
  ok(write(state, "new"), "replaces")
  eq(uv.fs_stat(state).mode % 512, 384, "the mode is kept")

  assert(uv.fs_symlink(state, dir .. "/link"))
  ok(write(dir .. "/link", "through the link"), "writes through a link")
  eq(uv.fs_lstat(dir .. "/link").type, "link", "the link stays a link")
  eq(read(state), "through the link\n", "its target has the text")

  assert(uv.fs_symlink(dir .. "/later", dir .. "/dangling"))
  ok(write(dir .. "/dangling", "x"), "writes through a dangling link")
  eq(uv.fs_lstat(dir .. "/dangling").type, "link", "the dangling link stays a link")
  eq(read(dir .. "/later"), "x\n", "its target was made")

  assert(uv.fs_link(state, dir .. "/hard"))
  ok(write(state, "both names"), "writes a file with two names")
  eq(read(dir .. "/hard"), "both names\n", "the other name has the text as well")

  if uv.getuid() ~= 0 then
    local locked = dir .. "/locked"
    assert(write(locked, "keep"))
    assert(uv.fs_chmod(locked, 292)) -- 0444
    eq((write(locked, "gone")), false, "a write-protected file is refused")
    eq(read(locked), "keep\n", "and keeps its text")

    -- a folder that takes no new entry: only the plain write is possible
    local closed = dir .. "/closed"
    vim.fn.mkdir(closed)
    assert(write(closed .. "/f", "one"))
    assert(uv.fs_chmod(closed, 365)) -- 0555
    ok(write(closed .. "/f", "two"), "writes in a folder that takes no new file")
    assert(uv.fs_chmod(closed, 493)) -- 0755
    eq(read(closed .. "/f"), "two\n", "with the new text")
  end

  ok(write("/dev/null", "x"), "a device is written, not replaced")
  eq(uv.fs_stat("/dev/null").type, "char", "it is still a device")

  vim.fn.delete(dir, "rf")
end
