-- TESTS/fs_write_callers_spec.lua -- the modules that rewrite a file of the user leave it whole on a full disk.

return function(H)
  local ok, eq = H.ok, H.eq
  local uv = vim.uv or vim.loop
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

  local function put(path, text)
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
  end

  local function on_a_full_disk(fn)
    local write = uv.fs_write
    H.with_patched(uv, "fs_write", function(fd, text, at)
      write(fd, text:sub(1, 3), at)
      return nil, "ENOSPC: no space left on device", "ENOSPC"
    end, fn)
  end

  -- the generated documents
  local group = vim.api.nvim_create_augroup("spec_write_callers", { clear = true })
  require("lib.nvim.bindings.autocmd").create("User", function() end, {
    group = group,
    pattern = "SpecWriteCallers",
    desc = "spec write callers",
  })
  require("lib.nvim.bindings.usercmd").create("SpecWriteCallers", function() end, { desc = "spec" })
  for _, name in ipairs({ "autocmd", "usercmd" }) do
    local docs = require("lib.nvim.bindings." .. name .. ".docs")
    local out = dir .. "/" .. name
    local opts = {
      dir = out,
      filter = function()
        return true
      end,
    }
    local done, err, written = docs.write(opts)
    eq(done, true, name .. ".docs: written: " .. tostring(err))
    ok(docs.check(opts), name .. ".docs: and up to date")
    local file = out .. "/" .. written[1]
    put(file, "the document as it was")
    on_a_full_disk(function()
      done, err = docs.write(opts)
    end)
    eq(done, false, name .. ".docs, full disk: reported")
    ok(tostring(err):find("ENOSPC", 1, true) ~= nil, name .. ".docs, full disk: " .. tostring(err))
    eq(read(file), "the document as it was", name .. ".docs, full disk: the document is whole")
  end
  vim.api.nvim_del_augroup_by_id(group)
  vim.api.nvim_del_user_command("SpecWriteCallers")

  -- the pattern catalogue
  do
    local usage = require("lib.nvim.dev.pattern_usage")
    local path = dir .. "/patterns.md"
    put(path, "before\n")
    H.with_patched(usage, "usage", function()
      return {}, 1
    end, function()
      H.with_patched(usage, "sync_lines", function()
        return { "after", "" }, 1
      end, function()
        local res, err
        on_a_full_disk(function()
          res, err = usage.sync({ path = path })
        end)
        eq(res, nil, "pattern_usage, full disk: reported")
        ok(tostring(err):find("ENOSPC", 1, true) ~= nil, "pattern_usage, full disk: the reason")
        eq(read(path), "before\n", "pattern_usage, full disk: the document is whole")
        ok((usage.sync({ path = path }) or {}).changed, "pattern_usage: written")
        eq(read(path), "after\n\n", "pattern_usage: the lines as writefile put them")
      end)
    end)
  end

  -- an image over one that is there
  do
    local path = dir .. "/image.png"
    local png = "\137PNG\r\n\26\n" .. "pixels"
    local opts = {
      platform = "linux",
      has = function()
        return true
      end,
      system = function()
        return { code = 0, stdout = png }
      end,
    }
    local save = require("lib.nvim.clipboard_image").save
    put(path, "the old image")
    local done, err
    on_a_full_disk(function()
      done, err = save(path, opts)
    end)
    eq(done, false, "clipboard_image, full disk: reported")
    ok(tostring(err):find("ENOSPC", 1, true) ~= nil, "clipboard_image, full disk: the reason")
    eq(read(path), "the old image", "clipboard_image, full disk: the old image is whole")
    ok(save(path, opts), "clipboard_image: saved")
    eq(read(path), png, "clipboard_image: byte for byte")
  end

  -- putting a file back
  do
    local checkpoint = require("lib.nvim.checkpoint")
    local path = dir .. "/tracked"
    put(path, "before\r\n\0")
    uv.fs_chmod(path, 384) -- 0600
    local cp = assert(checkpoint.create({ path }, { dir = dir .. "/checkpoints" }))
    put(path, "changed")
    uv.fs_chmod(path, 420) -- 0644
    local done, errors
    H.with_patched(uv, "fs_copyfile", function(_, to)
      put(to, "bef")
      uv.fs_unlink(to) -- as libuv does with a copy that fails
      return nil, "ENOSPC: no space left on device", "ENOSPC"
    end, function()
      done, errors = checkpoint.restore(cp)
    end)
    eq(done, false, "checkpoint, full disk: reported")
    eq(#errors, 1, "checkpoint, full disk: for the file")
    eq(read(path), "changed", "checkpoint, full disk: the file is whole")
    eq((checkpoint.restore(cp)), true, "checkpoint: put back")
    eq(read(path), "before\r\n\0", "checkpoint: byte for byte")
    if vim.fn.has("win32") == 0 then
      eq(uv.fs_stat(path).mode % 512, 384, "checkpoint: with the mode it had")
    end
  end

  -- a new file is new: one that turns up after the check is not emptied
  do
    local create = require("lib.nvim.fs.create_entry")
    local path = dir .. "/entry"
    put(path, "somebody's text")
    local done, _, err
    H.with_patched(vim.fn, "filereadable", function()
      return 0
    end, function()
      done, _, err = create(dir, "entry")
    end)
    eq(done, false, "create_entry: refused")
    ok(tostring(err):find("already exists", 1, true) ~= nil, "create_entry: " .. tostring(err))
    eq(read(path), "somebody's text", "create_entry: the text is there")
    eq((create(dir, "another")), true, "create_entry: a new one is made")
    eq(read(dir .. "/another"), "", "create_entry: empty")
  end

  vim.fn.delete(dir, "rf")
end
