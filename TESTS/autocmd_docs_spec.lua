-- TESTS/autocmd_docs_spec.lua — lib.nvim.bindings.autocmd.docs
--
-- Both cases here are "silently writes a wrong document" failures, which is
-- the one outcome this generator must not have: a page that omits things
-- without saying so is worse than no page, because the reader takes the table
-- for the whole list.

return function(H)
  local eq, ok = H.eq, H.ok

  local docs = require("lib.nvim.bindings.autocmd.docs")

  ---@param dir string
  ---@return string[]
  local function read_all(dir)
    local out = {}
    for _, name in ipairs(vim.fn.readdir(dir) or {}) do
      for line in io.lines(dir .. "/" .. name) do
        out[#out + 1] = line
      end
    end
    return out
  end

  ---Register an autocmd from a file that really lives under `root`, so its
  ---recorded `src` is an absolute path the way it is in a real session (under
  ---`nvim -l` the spec's own source is relative, which is exactly what the
  ---filter below cannot match).
  ---@param root string
  ---@param body string
  ---@return nil
  local function register_from(root, body)
    vim.fn.mkdir(root .. "/lua/specplugin", "p")
    local file = root .. "/lua/specplugin/init.lua"
    local fd = assert(io.open(file, "w"))
    fd:write(body)
    fd:close()
    dofile(file)
  end

  -- --------------------------------------------------- a Windows-shaped root
  -- Every path this module compares is forward-slashed, and `r.src` is
  -- normalized on the way in -- but `opts.root` was not. A caller passing what
  -- `vim.fn.fnamemodify()` hands back (backslashes, on Windows) matched no
  -- record at all and got an empty document with no error.
  do
    local base = (vim.fn.tempname():gsub("\\", "/"))
    local out = base .. "/out"
    vim.fn.mkdir(out, "p")

    register_from(
      base,
      [[
        require("lib.nvim.bindings.autocmd").create("User", function() end, {
          group = "spec_docs_group",
          pattern = "SpecDocsEvent",
          desc = "spec docs marker",
        })
      ]]
    )

    local written_ok, err = docs.write({ dir = out, root = base:gsub("/", "\\") })
    eq(written_ok, true, "write() succeeds for a backslashed root: " .. tostring(err))

    local body = table.concat(read_all(out), "\n")
    ok(
      body:find("spec docs marker", 1, true) ~= nil,
      "a backslashed root still matches the records it owns"
    )

    vim.api.nvim_del_augroup_by_name("spec_docs_group")
  end

  -- A page whose autocmds are gone is named by check(), as a hint: it is no drift, and nothing is deleted.
  do
    local base = (vim.fn.tempname():gsub("\\", "/"))
    local out = base .. "/out"
    vim.fn.mkdir(out, "p")
    local opts = { dir = out, root = base }
    register_from(
      base,
      [[
        local au = require("lib.nvim.bindings.autocmd")
        au.create("User", function() end, { group = "spec_docs_stay", pattern = "SpecStay" })
        au.create("CursorMoved", function() end, { group = "spec_docs_gone" })
      ]]
    )
    ok((docs.write(opts)), "write() with two families")
    local _, _, none = docs.check(opts)
    eq(#none, 0, "check: every page has its autocmds")

    require("lib.nvim.bindings.autocmd").group("spec_docs_gone", true)
    -- pages of somebody's own under a name of ours: one without the marker, one that only mentions it
    vim.fn.writefile({ "# Buffer autocommands", "", "By hand." }, out .. "/buffer.md")
    local marker = vim.fn.readfile(out .. "/cursor.md")[3]
    vim.fn.writefile({ "# About windows", "", "Generated pages say:", marker }, out .. "/window.md")
    local up_to_date, stale, leftover = docs.check(opts)
    eq(up_to_date, true, "check: a leftover page is no drift")
    eq(#stale, 0, "... and not listed as stale")
    eq(table.concat(leftover or {}, ","), "cursor.md", "... but named, and only ours")
    eq(vim.fn.filereadable(out .. "/cursor.md"), 1, "... and still there")

    local said = {}
    H.with_patched(docs, "check", function()
      return true, {}, { "cursor.md" }
    end, function()
      docs.create_usercmd("SpecDocsLeftover")
      H.with_patched(vim, "notify", function(msg)
        said[#said + 1] = msg
      end, function()
        vim.cmd("SpecDocsLeftoverCheck")
        vim.wait(1000, function()
          return #said >= 2
        end, 5)
      end)
    end)
    ok(table.concat(said, "\n"):find("cursor.md", 1, true), "the command names it")
    vim.api.nvim_del_user_command("SpecDocsLeftover")
    vim.api.nvim_del_user_command("SpecDocsLeftoverCheck")

    require("lib.nvim.bindings.autocmd").group("spec_docs_stay", true)
    _, _, leftover = docs.check(opts)
    eq(#leftover, 0, "check: nothing registered at all says nothing about the pages")
  end

  -- A checkout that is deleted after it was loaded is reported, not made again.
  do
    local base = (vim.fn.tempname():gsub("\\", "/"))
    register_from(
      base .. "/repo",
      [[
        require("lib.nvim.bindings.autocmd").create("User", function() end, {
          group = "spec_docs_deleted",
          pattern = "SpecDeleted",
        })
      ]]
    )
    eq(
      docs.write_all({ under = base, dry_run = true })[1].err,
      nil,
      "write_all: the repository is there"
    )
    vim.fn.delete(base .. "/repo", "rf")
    vim.cmd("messages clear")
    for _, dry_run in ipairs({ true, false }) do
      local results = docs.write_all({ under = base, dry_run = dry_run })
      eq(#results, 1, "write_all: a deleted repository is listed")
      ok(tostring(results[1].err):find("no longer there", 1, true), "... with the reason")
      eq(#results[1].written, 0, "... and nothing written")
    end
    eq(vim.fn.isdirectory(base .. "/repo"), 0, "... and its folder is not made again")
    eq(vim.trim(vim.fn.execute("messages")), "", "... and :messages stays empty")
    vim.api.nvim_del_augroup_by_name("spec_docs_deleted")
  end

  -- A pipe or a line break in a description or pattern does not end the cell: the row would lose its source.
  do
    local base = (vim.fn.tempname():gsub("\\", "/"))
    local out = base .. "/out"
    vim.fn.mkdir(out, "p")
    register_from(
      base,
      [[
        require("lib.nvim.bindings.autocmd").create("User", function() end, {
          group = "spec_docs_cells",
          pattern = "Spec|Pipe",
          desc = "one | two\nthree",
        })
      ]]
    )
    ok((docs.write({ dir = out, root = base })), "write() with a pipe in a description")
    local row
    for _, line in ipairs(read_all(out)) do
      if line:find("spec_docs_cells", 1, true) then
        row = line
      end
    end
    ok(
      row and row:find("| Spec\\|Pipe | one \\| two three | ", 1, true),
      "one row: " .. tostring(row)
    )
    vim.api.nvim_del_augroup_by_name("spec_docs_cells")
  end

  -- ------------------------------------------------- dispatchers are listed
  -- A dispatcher is ONE autocmd fanning out to N handlers, so the record table
  -- can only ever show a single row for it. Without the handler table below it,
  -- a page would claim one listener where several are -- the same failure, one
  -- level down.
  do
    local base = (vim.fn.tempname():gsub("\\", "/"))
    local out = base .. "/out"
    vim.fn.mkdir(out, "p")

    register_from(
      base,
      [[
        local d = require("lib.nvim.bindings.autocmd.dispatcher").new({
          event = "User",
          name = "spec_docs_dispatcher",
          group = "spec_docs_dispatcher",
          key = function(ev) return ev.match end,
        })
        d.register("SpecKey", {
          load = function() end,
          owner = "spec",
          desc = "spec dispatched handler",
        })
        d.attach()
      ]]
    )

    local written_ok, err = docs.write({ dir = out, root = base })
    eq(written_ok, true, "write() succeeds with a dispatcher registered: " .. tostring(err))

    local body = table.concat(read_all(out), "\n")
    ok(body:find("Dispatched handlers", 1, true) ~= nil, "the dispatcher section is rendered")
    ok(
      body:find("spec dispatched handler", 1, true) ~= nil,
      "a handler's desc reaches the page, not just the dispatcher's own autocmd"
    )
    ok(body:find("`SpecKey`", 1, true) ~= nil, "the handler's key is shown as its scope")

    vim.api.nvim_del_augroup_by_name("spec_docs_dispatcher")
  end
end
