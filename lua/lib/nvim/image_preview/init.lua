---@module 'lib.nvim.image_preview'
---@brief In-Neovim image preview via images.nvim, snacks.nvim or image.nvim (soft deps).
---@description
--- All three are optional. `detect()` reports which one is installed,
--- `preview()` renders a file into a floating window using it, and `draw()`
--- into a window the caller already has. None is
--- required: with no provider installed the image handler keeps its previous
--- behaviour of shelling out to the system viewer, with no prompt.
---
--- images.nvim is checked first and preferred when several are installed:
--- snacks.nvim and image.nvim both speak only the Kitty graphics protocol,
--- which native Windows Neovim in WezTerm never draws when it comes from
--- Neovim itself (see images.nvim's README, "Why not snacks.image or
--- image.nvim") — so on that setup both are silently non-functional here.
--- images.nvim draws via OSC 1337 instead, which does work there.
---
--- The three providers need different treatment:
---
---   images.nvim  — no buffer hook either; `images.browse.draw_in_window`
---                  (public, already used by images.nvim's own `:Image
---                  pickers` for exactly the same "draw into an arbitrary
---                  already-open window" need) targets the float's geometry
---                  directly. Cleared via `images.terminal.clear()` on close.
---   snacks.nvim  — `Snacks.image` hooks buffer loading for image files, so
---                  the float only has to `:edit` the path and snacks renders
---                  it. Nothing to place or clean up by hand.
---   image.nvim   — has no buffer hook; an image object is built from the
---                  file and rendered into the float's window explicitly, and
---                  must be cleared when that window closes.

require("lib.nvim.image_preview.@types")

local open_literal = require("lib.nvim.buffer.open_literal")

local M = {}

---Which in-Neovim preview provider is available, if any.
---
---images.nvim is preferred when several are installed: it is the only one of
---the three that draws anything on native Windows Neovim in WezTerm (see
---module doc above) — snacks/image.nvim are kept as the fallback for setups
---where they do work (Kitty-capable terminals).
---@return Lib.ImagePreview.Provider|nil
function M.detect()
  local ok_images, images = pcall(require, "images")
  if ok_images and type(images) == "table" and images.show then
    return "images.nvim"
  end

  local ok_snacks, snacks = pcall(require, "snacks")
  if ok_snacks and type(snacks) == "table" and snacks.image then
    return "snacks"
  end

  local ok_image = pcall(require, "image")
  if ok_image then
    return "image.nvim"
  end

  return nil
end

---Whether an in-Neovim preview is possible at all.
---@return boolean
function M.available()
  return M.detect() ~= nil
end

---Float geometry: a centred window at 80% of the editor, clamped so a very
---large or very small editor still yields something usable.
---@return table win_opts
local function float_opts()
  local width = math.max(20, math.floor(vim.o.columns * 0.8))
  local height = math.max(10, math.floor(vim.o.lines * 0.8))
  return {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    style = "minimal",
    border = "rounded",
  }
end

---Close `win` (and its buffer) on q/<Esc>, and run `on_close` when it goes.
---@param buf integer
---@param win integer
---@param on_close fun()|nil
local function wire_close(buf, win, on_close)
  local function close()
    if on_close then
      pcall(on_close)
    end
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end

  for _, lhs in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", lhs, close, { buffer = buf, nowait = true, silent = true })
  end

  -- Also covers the window being closed some other way (:q, <C-w>c), so an
  -- image.nvim placement is never left rendered over an unrelated buffer.
  require("lib.nvim.bindings.autocmd").create("WinClosed", function()
    if on_close then
      pcall(on_close)
    end
  end, {
    group = "lib_nvim_image_preview",
    pattern = tostring(win),
    once = true,
    desc = "lib.nvim.image_preview: clear the placement when its window closes",
  })
end

---Preview `path` in a floating window.
---@param path string  Absolute path to an image file
---@return boolean ok
---@return string|nil err
function M.preview(path)
  local provider = M.detect()
  if not provider then
    return false, "no image preview provider installed (images.nvim, snacks.nvim or image.nvim)"
  end

  if provider == "images.nvim" then
    local ok_guard, guard = pcall(require, "images.guard")
    if ok_guard then
      pcall(guard.check)
    end

    local buf = vim.api.nvim_create_buf(false, true)
    local win = vim.api.nvim_open_win(buf, true, float_opts())

    local ok, browse = pcall(require, "images.browse")
    local drawn = ok and browse.draw_in_window(path, win)
    if not drawn then
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
      if vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
      return false, "images.nvim could not draw " .. path
    end

    wire_close(buf, win, function()
      pcall(function()
        require("images.terminal").clear()
      end)
    end)
    return true
  end

  if provider == "snacks" then
    -- Snacks renders image files through its own buffer hook, so opening the
    -- path in the float is all that is needed.
    local buf = vim.api.nvim_create_buf(false, true)
    local win = vim.api.nvim_open_win(buf, true, float_opts())
    local ok, err = pcall(open_literal, path)
    if not ok then
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
      return false, tostring(err)
    end
    -- :edit replaced the scratch buffer with the file's own.
    wire_close(vim.api.nvim_win_get_buf(win), win, nil)
    return true
  end

  -- image.nvim: build and render explicitly, then clear on close.
  local image = require("image")
  local buf = vim.api.nvim_create_buf(false, true)
  local win = vim.api.nvim_open_win(buf, true, float_opts())

  local ok, img = pcall(image.from_file, path, {
    window = win,
    buffer = buf,
    with_virtual_padding = true,
  })

  if not ok or not img then
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    return false, ("image.nvim could not load %s: %s"):format(path, tostring(img))
  end

  local ok_render, render_err = pcall(function()
    img:render()
  end)
  if not ok_render then
    pcall(function()
      img:clear()
    end)
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    return false, tostring(render_err)
  end

  wire_close(buf, win, function()
    img:clear()
  end)
  return true
end

-- images.nvim holds one overlay for the whole terminal, so all three are module wide.
local requested = 0 -- the latest draw asked of images.nvim: an older one still pending is superseded
local pending ---@type integer|nil  # the accepted draw whose outcome is not in yet
local on_screen ---@type integer|nil  # the last one that reported its picture as drawn

---@param on_done fun(ok: boolean, err: string|nil)|nil
---@return fun(ok: boolean, err: string|nil) settle  Calls `on_done` once.
---@return fun() drop  Silences `settle` for good.
local function once(on_done)
  local settled = false
  return function(ok, err)
    if settled then
      return
    end
    settled = true
    if on_done then
      on_done(ok, err)
    end
  end, function()
    settled = true
  end
end

---@param path string
---@param win integer
---@param opts Lib.ImagePreview.DrawOpts
---@return Lib.ImagePreview.Drawn|nil
---@return string|nil err
local function draw_images_nvim(path, win, opts)
  local ok, picker = pcall(require, "images.integrations.picker")
  if not ok or type(picker) ~= "table" or type(picker.preview) ~= "function" then
    return nil, "this images.nvim has no images.integrations.picker to draw into a window"
  end
  if type(picker.available) == "function" then
    local asked, able = pcall(picker.available)
    if not asked then
      return nil, "images.nvim failed: " .. tostring(able)
    end
    if not able then
      return nil, "images.nvim says this terminal cannot show images"
    end
  end

  requested = requested + 1
  local ticket = requested
  local settle, drop = once(opts.on_done)
  local returned, finished, cleared = false, false, false

  ---@param drawn boolean
  ---@param why string|nil
  local function finish(drawn, why)
    finished = true
    if pending == ticket then
      pending = nil
    end
    -- A draw that failed leaves the picture before it on screen, and that one stays clearable.
    if drawn and not cleared then
      on_screen = ticket
    end
    settle(drawn, why)
  end

  -- A PDF page is rasterized first, so `on_ready` can run long after `draw` returned: an error
  -- thrown then stops the draw inside images.nvim, and the outcome still has to arrive.
  local on_ready = opts.on_ready
    and function()
      local ok_ready, ready_err = pcall(opts.on_ready)
      if not ok_ready then
        if returned then
          finish(false, tostring(ready_err))
        end
        error(ready_err, 0)
      end
    end

  local call_ok, accepted, err = pcall(picker.preview, win, path, {
    position = opts.position,
    scale = opts.scale,
    inset = opts.inset,
    page = opts.page,
    dpi = opts.dpi,
    on_ready = on_ready,
    on_done = function(drawn, why)
      -- images.nvim reports success for a draw it skipped: because a newer one came, or because
      -- its window closed before the deferred draw ran.
      if ticket ~= requested then
        finish(false, "superseded by a later draw")
      elseif drawn and not vim.api.nvim_win_is_valid(win) then
        finish(false, "the window was closed before the picture was drawn")
      else
        finish(drawn == true, why)
      end
    end,
  })
  if not call_ok or not accepted then
    drop()
    return nil, tostring((not call_ok and accepted) or err or "images.nvim could not draw " .. path)
  end
  returned = true
  if not finished then
    pending = ticket
  end

  return {
    provider = "images.nvim",
    clear = function()
      cleared = true
      drop()
      -- Only while this is the picture in play: a later one, shown or still on its way, would be
      -- taken away with it.
      if ticket == (pending or on_screen) then
        pending, on_screen = nil, nil
        pcall(picker.clear)
      end
    end,
  }
end

---@param path string
---@param win integer
---@param opts Lib.ImagePreview.DrawOpts
---@return Lib.ImagePreview.Drawn|nil
---@return string|nil err
local function draw_image_nvim(path, win, opts)
  if path:lower():match("%.pdf$") then
    return nil, "image.nvim cannot draw a PDF page"
  end

  local ok, img = pcall(function()
    return require("image").from_file(path, {
      window = win,
      buffer = vim.api.nvim_win_get_buf(win),
      with_virtual_padding = true,
    })
  end)
  if not ok or not img then
    return nil, ("image.nvim could not load %s: %s"):format(path, tostring(img))
  end

  local ok_render, render_err = pcall(function()
    if opts.on_ready then
      opts.on_ready()
    end
    img:render()
  end)
  if not ok_render then
    pcall(function()
      img:clear()
    end)
    return nil, tostring(render_err)
  end

  local autocmd = require("lib.nvim.bindings.autocmd")
  local cleared = false
  local watcher ---@type integer|nil
  local function clear()
    if cleared then
      return
    end
    cleared = true
    pcall(function()
      img:clear()
    end)
    if watcher then
      autocmd.delete(watcher)
    end
  end

  watcher = autocmd.create("WinClosed", clear, {
    group = "lib_nvim_image_preview",
    pattern = tostring(win),
    once = true,
    desc = "lib.nvim.image_preview: clear the placement when its window closes",
  })

  if opts.on_done then
    -- A throwing callback must not take the handle with it: the picture is on screen.
    local ok_done, done_err = pcall(opts.on_done, true, nil)
    if not ok_done then
      vim.schedule(function()
        error(done_err, 0)
      end)
    end
  end
  return { provider = "image.nvim", clear = clear }
end

---Draw an image, or the first page of a PDF, into a window the caller owns. The window and its
---buffer stay the caller's: nothing is opened, closed or mapped.
---
---A `nil` handle means nothing was drawn and nothing will be: `err` says why, `on_done` is not
---called. With a handle, `on_done` runs once with the outcome (images.nvim draws a tick later, a PDF
---page even later), unless `handle.clear()` came first.
---@param path string  Absolute path to an image or PDF file
---@param winid integer  0 = the current window
---@param opts Lib.ImagePreview.DrawOpts|nil
---@return Lib.ImagePreview.Drawn|nil handle
---@return string|nil err
function M.draw(path, winid, opts)
  opts = opts or {}
  if type(path) ~= "string" or path == "" then
    return nil, "no path to draw"
  end
  if type(winid) ~= "number" or not vim.api.nvim_win_is_valid(winid) then
    return nil, "not a valid window: " .. tostring(winid)
  end
  local win = winid == 0 and vim.api.nvim_get_current_win() or winid

  local provider = M.detect()
  if provider == "images.nvim" then
    return draw_images_nvim(path, win, opts)
  end
  if provider == "image.nvim" then
    return draw_image_nvim(path, win, opts)
  end
  if provider == "snacks" then
    return nil,
      "snacks.nvim draws by opening the file in its own buffer and cannot draw into a given window"
  end
  return nil, "no image preview provider installed (images.nvim, snacks.nvim or image.nvim)"
end

---@type Lib.ImagePreview
return M
