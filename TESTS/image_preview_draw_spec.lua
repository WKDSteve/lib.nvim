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
