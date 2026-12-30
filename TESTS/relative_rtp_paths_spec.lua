-- TESTS/relative_rtp_paths_spec.lua — paths a module takes from its own file hold after a `cd`, also when
-- lib.nvim was loaded over a relative path.

return function(H)
  local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
  local uv = vim.uv or vim.loop
  local before = vim.fn.getcwd()
  local elsewhere = vim.fn.tempname()
  vim.fn.mkdir(elsewhere, "p")

  local launch = "lib.nvim.companion.launch"
  local real_launch = package.loaded[launch]
  local handed
  package.loaded[launch] = {
    inner_argv = function(inner)
      handed = inner.root
      return nil, "stop here"
    end,
  }

  local ok, err = pcall(function()
    vim.api.nvim_set_current_dir(root)
    -- as `require` does over a relative runtime path: the source of the chunk is relative
    local ask = assert(loadfile("lua/lib/nvim/terminal/ask.lua"))()
    local companion = assert(loadfile("lua/lib/nvim/companion/init.lua"))()
    vim.api.nvim_set_current_dir(elsewhere)

    H.ok(uv.fs_stat(ask.script()) ~= nil, "nvim-ask is found: " .. ask.script())
    companion.open({ terminal = false, title = "t" })
    H.ok(handed ~= nil, "the companion was asked for its command line")
    H.ok(uv.fs_stat(handed .. "/lua/lib/nvim/companion") ~= nil, "it gets the root: " .. handed)
  end)

  package.loaded[launch] = real_launch
  vim.api.nvim_set_current_dir(before)
  vim.fn.delete(elsewhere, "rf")
  H.ok(ok, tostring(err))
end
