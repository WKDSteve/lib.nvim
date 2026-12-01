-- TESTS/collect_follow_spec.lua — lib.nvim.fs.collect_recursive with `follow`: a linked folder (a symlink, on
-- Windows a junction) is listed but not walked by default; with `follow = true` it is walked like a plain one,
-- each real folder once, so a link to an ancestor does not loop (ERR-34). The same for the async walk.

return function(H)
  local eq = H.eq
  local uv = vim.uv or vim.loop

  local collect = require("lib.nvim.fs.collect_recursive")

  local tmp = vim.fn.tempname()
  local base = tmp:gsub("\\", "/")
  local root = base .. "/case"
  local outside = base .. "/elsewhere"
  for _, path in ipairs({ root .. "/a.txt", root .. "/real/inner.txt", outside .. "/out.txt" }) do
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    vim.fn.writefile({ "x" }, path)
  end

  --- A link to a folder: a junction on Windows (no privilege needed), a symlink elsewhere.
  ---@param target string
  ---@param path string
  ---@return boolean
  local function link(target, path)
    local ok = uv.fs_symlink(target, path, { dir = true, junction = true })
    return ok == true
  end
  if not (link(outside, root .. "/linked") and link(root, root .. "/real/loop")) then
    print("n/a  a folder link cannot be made here")
    return
  end

  ---@param list string[]
  ---@return string  sorted, relative to the root, joined with commas
  local function rel(list)
    local out = {}
    for _, p in ipairs(list) do
      out[#out + 1] = (p:gsub("\\", "/")):sub(#root + 2)
    end
    table.sort(out)
    return table.concat(out, ",")
  end

  -- by default a linked folder is listed, not walked
  eq(rel((collect.files(root))), "a.txt,real/inner.txt", "a linked folder is not walked by default")
  local dirs = rel((collect.dirs(root)))
  eq(dirs, "linked,real,real/loop", "but it is listed as a folder")

  -- with follow: the link to the outside is walked; the link back to the root is not walked again
  local want = "a.txt,linked/out.txt,real/inner.txt"
  eq(
    rel((collect.files(root, { follow = true }))),
    want,
    "follow walks a linked folder, each real folder once"
  )

  local got
  collect.files_async(root, { follow = true }, function(paths)
    got = paths
  end)
  vim.wait(5000, function()
    return got ~= nil
  end, 10)
  eq(rel(got or {}), want, "the async walk follows the same way")

  vim.fn.delete(tmp, "rf")
end
