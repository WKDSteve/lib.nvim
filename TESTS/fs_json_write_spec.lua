-- TESTS/fs_json_write_spec.lua -- lib.nvim.fs.json.write: each write stages in its own temp file.

return function(H)
  local ok, eq = H.ok, H.eq
  local uv = vim.uv or vim.loop

  local function read(path)
    local f = io.open(path, "rb")
    if not f then
      return nil
    end
    local text = f:read("*a")
    f:close()
    return text
  end

  ---Names in `dir` ending in `.tmp`.
  local function temps(dir)
    local out, handle = {}, uv.fs_scandir(dir)
    while handle do
      local name = uv.fs_scandir_next(handle)
      if not name then
        break
      end
      if name:sub(-4) == ".tmp" then
        out[#out + 1] = name
      end
    end
    return out
  end

  local json = require("lib.nvim.fs.json")

  -- The temp name: next to the target, unique per call, still ending in `<ext>.tmp`.
  local a, b = json.tmp_path("/d/state.json"), json.tmp_path("/d/state.json")
  ok(a ~= b, "tmp_path: two calls give two names")
  ok(
    a:match("^/d/state%.[%d%-]+%.json%.tmp$") ~= nil,
    "tmp_path: same folder, ends in .json.tmp: " .. a
  )
  ok(
    json.tmp_path("/d/state"):match("^/d/state%.[%d%-]+%.tmp$") ~= nil,
    "tmp_path: no extension -> <path>.<id>.tmp"
  )
  ok(
    json.tmp_path("/d.x/.rc"):match("^/d%.x/%.rc%.[%d%-]+%.tmp$") ~= nil,
    "tmp_path: a dot name has no extension"
  )
  ok(
    json.tmp_path("C:\\d.x\\st"):match("^C:\\d%.x\\st%.[%d%-]+%.tmp$") ~= nil,
    "tmp_path: a dot in a folder is no extension"
  )

  -- Two writers interleaved (two Neovim instances on one file): A has staged its bytes, B is half way through its
  -- own, then A renames. With one shared `<path>.tmp` A renamed B's half file into place.
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local target = dir .. "/shared.json"
  -- Each writer stops before its rename: A with its whole content staged, B with its own.
  local rename = uv.fs_rename
  H.with_patched(uv, "fs_rename", function(...)
    if coroutine.running() then
      coroutine.yield("staged")
    end
    return rename(...)
  end, function()
    local function writer(who)
      return coroutine.create(function()
        return json.write(target, { who = who, pad = who:rep(200) })
      end)
    end
    local wa, wb = writer("A"), writer("B")
    assert(coroutine.resume(wa))
    assert(coroutine.resume(wb))
    eq(#temps(dir), 2, "interleaved: each has a temp file of its own")
    eq(read(target), nil, "interleaved: the target is not touched before the rename")
    local _, a_ok, a_err = coroutine.resume(wa)
    ok(a_ok, "interleaved: A succeeds: " .. tostring(a_err))
    local after_a = json.read(target)
    eq(after_a and after_a.who, "A", "interleaved: after A's rename the file is A's whole JSON")
    local _, b_ok, b_err = coroutine.resume(wb)
    ok(b_ok, "interleaved: B succeeds: " .. tostring(b_err))
    local final = json.read(target)
    eq(final and final.who, "B", "interleaved: the last writer wins with a whole JSON")
    eq(#temps(dir), 0, "interleaved: no temp file is left")
  end)
  eq(read(target):sub(-2), "}\n", "the text ends in a newline")

  -- A failed rename removes its own temp file, and only that one.
  local fail_dir = vim.fn.tempname()
  vim.fn.mkdir(fail_dir .. "/blocker.json/inner", "p") -- a non-empty folder where the file should go
  local foreign = fail_dir .. "/blocker.other.json.tmp"
  local function put(path, text)
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
  end
  put(foreign, "{}")
  local wrote, werr = json.write(fail_dir .. "/blocker.json", { v = 1 })
  eq(wrote, false, "rename failure: write reports false")
  ok(
    tostring(werr):find("rename failed", 1, true) ~= nil,
    "rename failure: names the step: " .. tostring(werr)
  )
  ok(
    vim.deep_equal(temps(fail_dir), { "blocker.other.json.tmp" }),
    "rename failure: own temp removed, a foreign one kept"
  )
  ok(read(foreign) ~= nil, "rename failure: the foreign temp file is untouched")

  -- A write that fails after opening (full disk) removes its partial temp file: a unique name is never overwritten
  -- by a later write, so every such failure would otherwise leave one more file behind.
  local wfail_dir = vim.fn.tempname()
  vim.fn.mkdir(wfail_dir, "p")
  local state = wfail_dir .. "/state.json"
  put(state, "the old state")
  local fs_write = uv.fs_write
  H.with_patched(uv, "fs_write", function(fd, text, at)
    fs_write(fd, text:sub(1, 3), at)
    return nil, "ENOSPC: no space left on device", "ENOSPC"
  end, function()
    local wf_ok, wf_err = json.write(state, { v = 1 })
    eq(wf_ok, false, "write failure: write reports false")
    ok(
      tostring(wf_err):find("^write failed: ENOSPC") ~= nil,
      "write failure: names the step once: " .. tostring(wf_err)
    )
  end)
  eq(#temps(wfail_dir), 0, "write failure: the partial temp file is removed")
  eq(read(state), "the old state", "write failure: the old content stays")
  local enc_ok, enc_err = json.write(state, { f = function() end })
  eq(enc_ok, false, "data that cannot be encoded: reported")
  ok(tostring(enc_err):find("^encode failed") ~= nil, "and named: " .. tostring(enc_err))
  eq(read(state), "the old state", "data that cannot be encoded: the file is not touched")

  -- What a rename would change or cannot do is left to fs.write.atomic.
  H.with_patched(uv, "fs_rename", function()
    return nil, "EPERM: operation not permitted", "EPERM"
  end, function()
    ok(json.write(state, { v = 1 }), "rename refused: written all the same")
  end)
  eq((json.read(state) or {}).v, 1, "rename refused: the new content")
  if uv.fs_link(state, wfail_dir .. "/second.json") then
    ok(json.write(state, { v = 2 }), "hard link: written")
    eq((json.read(wfail_dir .. "/second.json") or {}).v, 2, "hard link: under both names")
  end
  if uv.fs_symlink(wfail_dir .. "/later.json", wfail_dir .. "/link.json") then
    ok(json.write(wfail_dir .. "/link.json", { v = 3 }), "dangling link: written")
    eq(uv.fs_lstat(wfail_dir .. "/link.json").type, "link", "dangling link: stays a link")
    eq((json.read(wfail_dir .. "/later.json") or {}).v, 3, "dangling link: its target is made")
  end
  ok(json.write(wfail_dir .. "/new/dir/x.json", {}), "a missing folder is created")

  -- The mode of the replaced file is kept: a private file does not become readable for others.
  if vim.fn.has("win32") == 0 then
    local private = dir .. "/private.json"
    ok(json.write(private, { v = 1 }), "mode: first write")
    uv.fs_chmod(private, 384) -- 0600
    ok(json.write(private, { v = 2 }), "mode: second write")
    eq(uv.fs_stat(private).mode % 512, 384, "mode: 0600 survives a rewrite")
  end

  vim.fn.delete(dir, "rf")
  vim.fn.delete(fail_dir, "rf")
  vim.fn.delete(wfail_dir, "rf")
end
