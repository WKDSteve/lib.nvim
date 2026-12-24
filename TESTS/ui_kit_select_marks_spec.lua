-- TESTS/ui_kit_select_marks_spec.lua -- a multi-select draws the mark that a <Tab> changed, not all of them again.

return function(H)
  local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
  dofile(dir .. "/typed_child.lua").with(function(child)
    child.lua([[
      surf = kit.select({
        multi = true,
        items = { "one", { lines = { "two", "of two rows" } }, "three", "four" },
        on_select = function(picked) got[1] = #picked end,
      })
      set = 0
      local set_extmark = vim.api.nvim_buf_set_extmark
      vim.api.nvim_buf_set_extmark = function(buf, ns, row, col, opts)
        if opts.line_hl_group == "KitAccent" then
          set = set + 1
        end
        return set_extmark(buf, ns, row, col, opts)
      end
      function marked()
        local rows = {}
        for _, m in ipairs(vim.api.nvim_buf_get_extmarks(surf.bufnr, -1, 0, -1, { details = true })) do
          if m[4].line_hl_group == "KitAccent" then
            rows[#rows + 1] = m[2]
          end
        end
        table.sort(rows)
        return table.concat(rows, ",")
      end]])

    child.type("<Tab>j<Tab>j<Tab>j<Tab>")
    H.eq(child.lua("return marked()"), "0,1,2,3,4", "every row of every marked entry")
    H.eq(child.lua("return set"), 5, "each of them drawn once")

    child.type("kk<Tab>")
    H.eq(child.lua("return marked()"), "0,3,4", "only the second entry is unmarked")
    H.eq(child.lua("return set"), 5, "the others are not drawn again")

    child.type("<CR>")
    H.eq(child.wait("got[1]"), 3, "the marked ones are picked")
  end)
end
