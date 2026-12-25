-- TESTS/image_preview_draw_spec.lua — lib.nvim.image_preview.draw into a window of the caller,
-- against fakes of images.nvim, image.nvim and snacks (nothing is rendered, no program runs).

return function(H)
  local eq = H.eq
  local ip = require("lib.nvim.image_preview")

  local names = { "images", "images.integrations.picker", "snacks", "image" }
  local saved, saved_preload = {}, {}
  for _, name in ipairs(names) do
    saved[name], saved_preload[name] = package.loaded[name], package.preload[name]
  end

  local buf = vim.api.nvim_create_buf(false, true)
  local win = vim.api.nvim_open_win(buf, false, {
    relative = "editor",
    width = 20,
    height = 5,
    row = 1,
    col = 1,
  })

  local function only(fakes)
    for _, name in ipairs(names) do
      package.loaded[name] = fakes[name]
      -- an installed provider on the runtimepath must not answer for a missing fake
      package.preload[name] = function()
        error("not installed: " .. name)
      end
    end
  end

  local function run()
    -- images.nvim: the picker surface, with the outcome held back like the deferred draw
    local calls, clears, finish = {}, 0, {}
    local picker = {
      available = function()
        return true
      end,
      preview = function(w, file, o)
        if file:match("%.txt$") then
          return false, "not an image: " .. file
        end
        calls[#calls + 1] = { win = w, file = file, opts = o }
        finish[#finish + 1] = o.on_done
        return true
      end,
      clear = function()
        clears = clears + 1
      end,
    }
    only({ images = { show = function() end }, ["images.integrations.picker"] = picker })

    local wins_before = #vim.api.nvim_list_wins()
    local outcomes = {}
    local function note(tag)
      return function(ok, err)
        outcomes[#outcomes + 1] = { tag = tag, ok = ok, err = err }
      end
    end

    local a, err = ip.draw("C:/x/a.png", win, { on_done = note("a"), page = 2, inset = 1 })
    H.ok(a ~= nil, "images.nvim: accepted: " .. tostring(err))
    eq(a.provider, "images.nvim", "images.nvim: provider")
    eq(calls[1].win, win, "images.nvim: draws into the given window")
    eq(calls[1].opts.page, 2, "images.nvim: page is passed on")
    eq(calls[1].opts.inset, 1, "images.nvim: inset is passed on")
    eq(#vim.api.nvim_list_wins(), wins_before, "images.nvim: no window of its own")
    eq(vim.api.nvim_win_get_buf(win), buf, "images.nvim: the buffer stays")
    eq(#outcomes, 0, "images.nvim: no outcome before the draw")
    finish[1](true)
    finish[1](true)
    eq(#outcomes, 1, "images.nvim: on_done once")
    eq(outcomes[1].ok, true, "images.nvim: drawn")

    local _, why = ip.draw("C:/x/a.txt", win, { on_done = note("txt") })
    eq(why, "not an image: C:/x/a.txt", "images.nvim: its reason for a refusal")
    eq(#outcomes, 1, "images.nvim: no on_done for a refusal")

    -- a later draw supersedes a pending one, and the older handle leaves its picture alone
    outcomes = {}
    local b = ip.draw("C:/x/b.pdf", win, { on_done = note("b") })
    local c = ip.draw("C:/x/c.png", win, { on_done = note("c") })
    finish[2](true) -- images.nvim says true for a draw it skipped
    eq(outcomes[1].ok, false, "superseded: not drawn")
    eq(outcomes[1].err, "superseded by a later draw", "superseded: reason")
    b.clear()
    eq(clears, 0, "an older handle does not clear the newer picture")
    c.clear()
    c.clear()
    eq(clears, 1, "the latest handle clears once")
    finish[3](true)
    eq(#outcomes, 1, "no on_done after clear()")

    picker.available = function()
      return false
    end
    local none, unable = ip.draw("C:/x/a.png", win)
    eq(none, nil, "terminal cannot show images: refused")
    H.ok(unable:find("cannot show images", 1, true) ~= nil, "terminal: reason")

    only({ images = { show = function() end } })
    local _, old = ip.draw("C:/x/a.png", win)
    H.ok(old:find("images.integrations.picker", 1, true) ~= nil, "old images.nvim: reason")

    -- image.nvim
    local rendered, cleared, from = 0, 0, nil
    only({
      image = {
        from_file = function(path, o)
          from = { path = path, opts = o }
          return {
            render = function()
              rendered = rendered + 1
            end,
            clear = function()
              cleared = cleared + 1
            end,
          }
        end,
      },
    })
    outcomes = {}
    local ready = 0
    local d = ip.draw("C:/x/d.png", win, {
      on_done = note("d"),
      on_ready = function()
        ready = ready + 1
      end,
    })
    eq(d.provider, "image.nvim", "image.nvim: provider")
    eq(from.opts.window, win, "image.nvim: the given window")
    eq(from.opts.buffer, buf, "image.nvim: its buffer")
    eq(rendered, 1, "image.nvim: rendered")
    eq(ready, 1, "image.nvim: on_ready")
    eq(outcomes[1].ok, true, "image.nvim: on_done")
    d.clear()
    d.clear()
    eq(cleared, 1, "image.nvim: cleared once")

    local _, pdf = ip.draw("C:/x/d.PDF", win)
    eq(pdf, "image.nvim cannot draw a PDF page", "image.nvim: no PDF")

    -- the picture goes with its window
    local other = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
      relative = "editor",
      width = 10,
      height = 3,
      row = 8,
      col = 1,
    })
    ip.draw("C:/x/e.png", other)
    vim.api.nvim_win_close(other, true)
    eq(cleared, 2, "image.nvim: cleared when the window closes")

    -- a cleared handle takes its WinClosed watcher with it
    local function watchers()
      return #vim.api.nvim_get_autocmds({ group = "lib_nvim_image_preview", event = "WinClosed" })
    end
    local before = watchers()
    ip.draw("C:/x/f.png", win).clear()
    eq(watchers(), before, "image.nvim: no watcher left after clear()")

    -- a callback of the caller that throws leaves no picture without a handle
    cleared = 0
    local fine, got, ready_err = pcall(ip.draw, "C:/x/g.png", win, {
      on_ready = function()
        error("boom in on_ready")
      end,
    })
    H.ok(fine, "image.nvim: a throwing on_ready does not escape: " .. tostring(got))
    eq(got, nil, "image.nvim: throwing on_ready: no handle")
    H.ok(
      ready_err:find("boom in on_ready", 1, true) ~= nil,
      "image.nvim: throwing on_ready: reason"
    )
    eq(cleared, 1, "image.nvim: throwing on_ready: the loaded image is cleared")

    local schedule, later = vim.schedule, {}
    vim.schedule = function(fn)
      later[#later + 1] = fn
    end
    local done_ok, handle = pcall(ip.draw, "C:/x/h.png", win, {
      on_done = function()
        error("boom in on_done")
      end,
    })
    vim.schedule = schedule
    H.ok(done_ok and handle ~= nil, "image.nvim: a throwing on_done keeps the handle")
    H.ok(not pcall(later[1]), "image.nvim: the error of on_done is still raised")
    handle.clear()

    -- images.nvim again, for what can go wrong between the request and the picture
    local wipes, pending_done, late_ready = 0, {}, nil
    local flaky = {
      available = function()
        return true
      end,
      preview = function(_, _, o)
        pending_done[#pending_done + 1] = o.on_done
        late_ready = o.on_ready
        return true
      end,
      clear = function()
        wipes = wipes + 1
      end,
    }
    only({ images = { show = function() end }, ["images.integrations.picker"] = flaky })

    -- clear() of a superseded picture leaves the newer one, drawn or pending
    local old_one = ip.draw("C:/x/a.png", win)
    pending_done[1](true)
    local newer = ip.draw("C:/x/b.png", win)
    old_one.clear()
    eq(wipes, 0, "clear() of the older picture leaves a pending newer one")
    pending_done[2](true)
    old_one.clear()
    eq(wipes, 0, "clear() of the older picture leaves the newer one")
    newer.clear()
    newer.clear()
    eq(wipes, 1, "the newer picture is cleared once")

    -- images.nvim says true for the draw that clear() has just skipped
    pending_done, wipes = {}, 0
    local early = ip.draw("C:/x/a.png", win)
    early.clear()
    pending_done[1](true)
    early.clear()
    eq(wipes, 1, "a picture cleared while pending is cleared once")

    -- a newer draw that fails leaves the older picture, which stays clearable
    pending_done, wipes = {}, 0
    local kept = ip.draw("C:/x/a.png", win)
    pending_done[1](true)
    local broken = ip.draw("C:/x/broken.pdf", win)
    pending_done[2](false, "could not rasterize the page")
    broken.clear()
    eq(wipes, 0, "a draw that failed has nothing to clear")
    kept.clear()
    eq(wipes, 1, "the picture under a failed draw can still be cleared")

    -- images.nvim says true for a draw it skipped because the window closed
    pending_done = {}
    local gone = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
      relative = "editor",
      width = 10,
      height = 3,
      row = 8,
      col = 1,
    })
    local outcome
    ip.draw("C:/x/a.png", gone, {
      on_done = function(done, reason)
        outcome = { done, reason }
      end,
    })
    vim.api.nvim_win_close(gone, true)
    pending_done[1](true)
    eq(outcome[1], false, "window closed before the draw: not drawn")
    H.ok(outcome[2]:find("window was closed", 1, true) ~= nil, "window closed: reason")

    -- on_ready of a PDF page runs later: when it throws there, the outcome still arrives
    outcome = nil
    ip.draw("C:/x/a.pdf", win, {
      on_ready = function()
        error("boom late")
      end,
      on_done = function(done, reason)
        outcome = { done, reason }
      end,
    })
    H.ok(not pcall(late_ready), "the error stops the draw inside images.nvim")
    H.ok(outcome ~= nil, "a late throwing on_ready: on_done runs")
    eq(outcome[1], false, "a late throwing on_ready: not drawn")
    H.ok(outcome[2]:find("boom late", 1, true) ~= nil, "a late throwing on_ready: reason")

    flaky.available = function()
      error("no config")
    end
    local asked_ok, none_again, why_again = pcall(ip.draw, "C:/x/a.png", win)
    H.ok(asked_ok, "a throwing available() does not escape: " .. tostring(none_again))
    eq(none_again, nil, "a throwing available(): no handle")
    H.ok(why_again:find("no config", 1, true) ~= nil, "a throwing available(): reason")

    -- snacks cannot, and says so
    only({ snacks = { image = {} } })
    local s, snacks_why = ip.draw("C:/x/a.png", win)
    eq(s, nil, "snacks: refused")
    H.ok(snacks_why:find("snacks", 1, true) ~= nil, "snacks: reason")
    eq(vim.api.nvim_win_get_buf(win), buf, "snacks: the buffer stays")

    only({})
    local _, missing = ip.draw("C:/x/a.png", win)
    H.ok(missing:find("no image preview provider", 1, true) ~= nil, "no provider: reason")

    local _, bad = ip.draw("C:/x/a.png", 999999)
    H.ok(bad:find("not a valid window", 1, true) ~= nil, "invalid window")
    local _, empty = ip.draw("", win)
    eq(empty, "no path to draw", "empty path")
  end

  local ok, err = pcall(run)
  for _, name in ipairs(names) do
    package.loaded[name], package.preload[name] = saved[name], saved_preload[name]
  end
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_close(win, true)
  end
  assert(ok, err)
end
