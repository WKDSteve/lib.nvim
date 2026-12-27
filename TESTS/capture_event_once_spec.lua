-- TESTS/capture_event_once_spec.lua -- buf_win_tab.capture without a callback emits its User event
-- once, with and without something to capture.

return function(H)
  local eq = H.eq
  local capture = require("lib.nvim.buf_win_tab.capture").capture
  local api = vim.api

  local events = {}
  local au = api.nvim_create_autocmd("User", {
    pattern = "BufWinCapture",
    callback = function(ev)
      events[#events + 1] = ev.data
    end,
  })
  local function settle()
    vim.wait(100, function()
      return false
    end, 10)
  end

  vim.cmd("silent! only")
  local result = capture("new", { emit_event = true, timeout = 100, interval = 10 })
  settle()
  eq(#result.wins, 1, "the new window is captured")
  eq(#events, 1, "captured: one event")
  vim.cmd("silent! bwipeout!")

  events = {}
  result = capture("let g:lib_spec_capture = 1", { emit_event = true, timeout = 60, interval = 10 })
  settle()
  vim.g.lib_spec_capture = nil
  eq(#result.wins + #result.bufs, 0, "nothing to capture")
  eq(#events, 1, "timed out: one event")

  -- with a callback: the answer comes through it, with one event
  events = {}
  local answers = 0
  eq(
    capture("new", { emit_event = true, timeout = 100, interval = 10 }, function()
      answers = answers + 1
    end),
    nil,
    "with a callback nothing is returned"
  )
  settle()
  eq(answers, 1, "callback: once")
  eq(#events, 1, "callback: one event")
  vim.cmd("silent! bwipeout!")

  api.nvim_del_autocmd(au)
end
