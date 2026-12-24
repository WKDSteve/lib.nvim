-- TESTS/deps_multiline_why_spec.lua -- a tool's `why` may span lines (install.json allows it): the report
-- and view lines must still be single lines, or `nvim_buf_set_lines` refuses the whole report.

return function(H)
  local eq, ok = H.eq, H.ok
  local project = require("lib.nvim.deps.project")
  local view = require("lib.nvim.deps.view")

  local function assert_buffer_lines(lines, label)
    for i, line in ipairs(lines) do
      ok(not line:find("\n", 1, true), label .. ": line " .. i .. " holds no newline")
    end
    local buf = vim.api.nvim_create_buf(false, true)
    local set = pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false, lines)
    vim.api.nvim_buf_delete(buf, { force = true })
    ok(set, label .. ": the buffer takes the lines")
  end

  local why = "first line of the reason\nsecond line of the reason"
  local tool = { bin = "zz_no_such_tool_for_why", pkg = {}, why = why, required = false }

  -- view (`:Lib deps status` / `show`)
  local rendered = view.render("demo", { tools = { tool }, errors = {} })
  assert_buffer_lines(rendered.lines, "view")
  local seen = 0
  for i, line in ipairs(rendered.lines) do
    if line:find("line of the reason", 1, true) then
      seen = seen + 1
      eq(rendered.line_tools[i], tool, "view: every line of the reason belongs to its tool")
    end
  end
  eq(seen, 2, "view: both lines of the reason are shown")

  -- project report (`:Lib deps project`), with a multi-line error text as well
  local scan = project.count("/r", { "/r/a.lua" })
  local report = project.report(scan, {
    registered = false,
    tools = function()
      return { lua = { tool } }
    end,
  })
  report.problems = { "broken table:\nstack traceback" }
  local lines = project.lines(report)
  assert_buffer_lines(lines, "project")
  local text = table.concat(lines, "\n")
  ok(text:find("second line of the reason", 1, true), "project: the second line is shown")
  ok(text:find("stack traceback", 1, true), "project: the second line of a problem is shown")
end
