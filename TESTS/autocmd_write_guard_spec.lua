-- TESTS/autocmd_write_guard_spec.lua -- autocmd.write_guard cancels a write the user types.
-- An `error()` in a Lua BufWritePre callback stops `pcall(vim.cmd, "write")` but not a typed `:w`,
-- so a spec that writes from Lua proves nothing: this one types into an embedded Neovim.

return function(H)
  local eq, ok = H.eq, H.ok
  local lib_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")

  --- Type `keys` in a child that has `guard` (Lua source of a function) and a changed buffer.
  ---@return string on_disk
  ---@return string messages
  ---@return boolean alive
  local function typed(guard, keys)
    local file = dir .. "/file.txt"
    vim.fn.writefile({ "old" }, file)
    local chan = vim.fn.jobstart(
      { vim.v.progpath, "-n", "-i", "NONE", "-u", "NONE", "--embed", "--headless" },
      { rpc = true }
    )
    ok(chan > 0, "the child Neovim starts")
    local passed, disk, messages, alive = pcall(function()
      vim.rpcrequest(chan, "nvim_ui_attach", 200, 24, {})
      vim.rpcrequest(
        chan,
        "nvim_exec_lua",
        [[local root, file, guard = ...
          vim.opt.runtimepath:prepend(root)
          vim.cmd.edit(vim.fn.fnameescape(file))
          vim.api.nvim_buf_set_lines(0, 0, -1, false, { "new" })
          require("lib.nvim.bindings.autocmd").write_guard(assert(loadstring("return " .. guard))(), {
            group = "guard-spec",
            pattern = "*.txt",
          })]],
        { lib_root, file, guard }
      )
      vim.rpcrequest(chan, "nvim_input", keys)
      -- typed input is worked off before the next request that has to wait for the main loop;
      -- a hit-enter prompt blocks such a request, get_mode does not
      local is_alive = true
      vim.wait(10000, function()
        local answered, mode = pcall(vim.rpcrequest, chan, "nvim_get_mode")
        if not answered then
          is_alive = false
          return true
        end
        if mode.blocking then
          vim.rpcrequest(chan, "nvim_input", "<CR>")
          return false
        end
        if mode.mode ~= "n" then
          return false
        end
        if vim.rpcrequest(chan, "nvim_eval", "get(g:, 'typed_done', 0)") == 1 then
          return true
        end
        -- a refused write drops what was typed ahead, so ask until it is answered
        vim.rpcrequest(chan, "nvim_input", ":let g:typed_done = 1<CR>")
        return false
      end, 20)
      local text = is_alive
          and vim.rpcrequest(chan, "nvim_exec2", "messages", { output = true }).output
        or ""
      return vim.fn.readfile(file)[1], text, is_alive
    end)
    pcall(vim.fn.jobstop, chan)
    if not passed then
      error(disk, 0)
    end
    return disk, messages, alive
  end

  local refuse = 'function() return "it\'s\\nnot ready" end'

  local passed, err = pcall(function()
    local disk, messages = typed(refuse, ":w<CR>")
    eq(disk, "old", ":w does not touch the file")
    ok(messages:find("write refused: it's not ready", 1, true), "the reason is shown: " .. messages)

    local wq_disk, _, alive = typed(refuse, ":wq<CR>")
    eq(wq_disk, "old", ":wq does not write either")
    eq(alive, true, "and does not quit")

    -- a `throw` in the autocmd is dropped by `:silent!`, and the file is written
    for _, keys in ipairs({ ":silent! w<CR>", ":silent! wq<CR>", ":wall<CR>", ":x<CR>" }) do
      disk, messages, alive = typed(refuse, keys)
      eq(disk, "old", keys .. " does not write")
      eq(alive, true, keys .. " does not quit")
      local _, said = messages:gsub("write refused: it's not ready", "")
      eq(said, 1, keys .. " says why, once: " .. messages)
    end

    -- a write from Lua gets the reason as its error, not only "Keyboard interrupt"
    disk, messages = typed(
      refuse,
      ":lua local _, e = pcall(vim.cmd, 'write'); print('from Lua: ' .. e:gsub('.*write', 'write'))<CR>"
    )
    eq(disk, "old", "a write from Lua does not touch the file")
    ok(messages:find("from Lua: write refused: it's not ready", 1, true), "its error: " .. messages)

    disk = typed("function() error('boom') end", ":w<CR>")
    eq(disk, "old", "an error in the guard refuses")
    disk = typed("function() return false end", ":w<CR>")
    eq(disk, "old", "so does false")

    disk = typed(
      "function(a) return (a.buf == vim.api.nvim_get_current_buf() and a.file:match('file.txt$')) and true or 'args' end",
      ":w<CR>"
    )
    eq(disk, "new", "true lets the write go on, and the guard knows the buffer and the file")
    disk = typed("function() end", ":w<CR>")
    eq(disk, "new", "so does returning nothing")
  end)
  vim.fn.delete(dir, "rf")
  if not passed then
    error(err, 0)
  end

  -- the record, as for every other autocmd
  local autocmd = require("lib.nvim.bindings.autocmd")
  local id = autocmd.write_guard(function() end, { group = "guard-spec", desc = "a guard" })
  local record = autocmd.registered({ group = "guard-spec" })[1]
  eq(record.id, id, "it is in the registry")
  eq(record.events[1], "BufWritePre", "with its event")
  eq(record.desc, "a guard", "its description")
  ok(record.src:find("autocmd_write_guard_spec.lua", 1, true), "and the caller: " .. record.src)
  eq(autocmd.delete(id), true, "and can be deleted")
  vim.api.nvim_del_augroup_by_name("guard-spec")
end
