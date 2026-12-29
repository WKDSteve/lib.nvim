---@module 'lib.nvim.pick.fallback'
---What answers `lib.nvim.pick` when no provider is registered: `kit.select`, `kit.picker` and `fs.fast`.
---Nothing here is public; `lib.nvim.pick` calls it.

local M = {}

---@param fn function|nil
---@return fun(...)
local function once(fn)
  local fired = false
  return function(...)
    if fired or not fn then
      return
    end
    fired = true
    return fn(...)
  end
end
M.once = once

---@param items any[]
---@param opts Lib.Pick.SelectOpts
---@param on_choice fun(item: any|nil, idx: integer|nil)
---@return boolean opened  `false`, and why, only for a call that names its engine; `on_choice` counts for nothing then.
---@return string|nil reason
function M.select(items, opts, on_choice)
  local done = once(on_choice)
  if type(items) ~= "table" or #items == 0 then
    vim.schedule(function()
      done(nil, nil)
    end)
    return true
  end
  local dismissed = false
  local ok, surface = pcall(require("lib.nvim.ui.kit.select").open, {
    items = items,
    title = opts.prompt,
    format_item = opts.format_item,
    initial_index = opts.initial_index,
    respect_override = opts.respect_override,
    relative = opts.relative,
    on_select = function(item, idx)
      done(item, idx)
    end,
    on_cancel = function()
      dismissed = true
      done(nil, nil)
    end,
  })
  if opts.engine and not ok then
    error(surface, 0)
  end
  -- its float did not open: it says so with a dismissal. A `vim.ui.select` it hands over to may answer at once, too.
  if opts.engine and not surface and dismissed and not opts.respect_override then
    return false, "the chooser did not open"
  end
  if not ok then
    vim.schedule(function()
      done(nil, nil)
    end)
    vim.notify("lib.nvim.pick: select failed: " .. tostring(surface), vim.log.levels.WARN)
  end
  return true
end

---A description of a preview (`file`/`line`, `lines`/`ft`) drawn into a kit surface.
---@param surface table
---@param desc table
local function draw_preview(surface, desc)
  local lines = desc.lines
  local ft = desc.ft
  if not lines and desc.file then
    local ok, read = pcall(vim.fn.readfile, desc.file, "", 400)
    lines = ok and read or { "(cannot read " .. desc.file .. ")" }
    ft = ft or vim.filetype.match({ filename = desc.file })
  end
  surface:set_lines(lines or {})
  if ft and surface.bufnr and vim.api.nvim_buf_is_valid(surface.bufnr) then
    pcall(vim.api.nvim_set_option_value, "filetype", ft, { buf = surface.bufnr })
  end
  if desc.line and surface.winid and vim.api.nvim_win_is_valid(surface.winid) then
    pcall(vim.api.nvim_win_set_cursor, surface.winid, { math.max(1, desc.line), 0 })
  end
end

---@param opts Lib.Pick.ListOpts
---@return Lib.Pick.Handle|nil
function M.list(opts)
  local picker = require("lib.nvim.ui.kit.picker")
  local settled = false
  local closed = false
  local finished = false
  ---@type any[]
  local items = type(opts.items) == "table" and vim.list_slice(opts.items) or {}
  local render_queued = false
  local stop_stream
  local kit ---@type table|nil
  ---@diagnostic disable-next-line: missing-fields
  local handle = {} ---@type Lib.Pick.Handle

  local function selection()
    local current = kit and kit.current()
    local marked = kit and kit.marked() or {}
    return {
      current = current,
      marked = marked,
      items = #marked > 0 and marked or (current ~= nil and { current } or {}),
      query = kit and kit.query() or nil,
    }
  end

  local function finish()
    closed = true
    if stop_stream then
      pcall(stop_stream)
      stop_stream = nil
    end
  end

  local function settle_cancel()
    if settled then
      return
    end
    settled = true
    if opts.on_cancel then
      opts.on_cancel()
    end
  end

  local keys = {}
  for _, action in pairs(opts.actions or {}) do
    if type(action) == "table" and action.key and action.fn then
      keys[action.key] = function()
        local sel = selection()
        if action.close == false then
          action.fn(sel, handle)
          return
        end
        settled = true
        handle.close()
        action.fn(sel, handle)
      end
    end
  end

  local preview
  local places = not opts.preview and opts.location
  if places then
    local item_at
    local drawer = require("lib.nvim.pick.engines.place").new(places, function()
      return item_at
    end)
    preview = function(item, surface)
      item_at = item
      draw_preview(surface, drawer.preview(1))
    end
  elseif opts.preview then
    preview = function(item, surface)
      local desc = opts.preview(item, surface)
      if type(desc) == "table" then
        draw_preview(surface, desc)
      end
    end
  end

  kit = picker.open({
    items = {},
    key = opts.key,
    text = opts.text,
    format = opts.format,
    selectable = opts.selectable,
    marks = opts.marks,
    title = opts.title,
    preview = preview,
    on_move = opts.on_move,
    keys = keys,
    on_submit = function(_, _, item)
      if settled then
        return
      end
      settled = true
      local current = item
      local marked = kit.marked()
      if opts.on_select then
        opts.on_select(current, {
          current = current,
          marked = marked,
          items = #marked > 0 and marked or { current },
          query = kit.query(),
        })
      end
    end,
    on_close = function()
      finish()
      if opts.on_close then
        local ok, err = pcall(opts.on_close)
        if not ok then
          vim.notify("lib.nvim.pick: on_close failed: " .. tostring(err), vim.log.levels.WARN)
        end
      end
      -- a submit closes the prompt before it calls back: a dismissal is told one tick later
      vim.schedule(settle_cancel)
    end,
  })
  if not kit then
    vim.schedule(settle_cancel)
    return nil
  end

  if opts.query and opts.query ~= "" then
    local prompt = kit.slots.prompt
    pcall(vim.api.nvim_buf_set_lines, prompt.bufnr, 0, 1, false, { opts.query })
    pcall(vim.api.nvim_win_set_cursor, prompt.winid, { 1, #opts.query })
  end
  kit.set_items(items, { cursor_key = opts.cursor_key })

  local function render()
    render_queued = false
    if not closed then
      kit.set_items(items, { keep_marks = true })
    end
  end

  function handle.set_items(new_items, o)
    if closed then
      return
    end
    o = o or {}
    items = vim.list_slice(new_items or {})
    kit.set_items(items, {
      keep_marks = o.keep_marks,
      cursor_key = o.cursor_key,
    })
  end

  function handle.append(batch)
    if closed or type(batch) ~= "table" or #batch == 0 then
      return
    end
    vim.list_extend(items, batch)
    -- coalesced: a producer that emits a batch per line costs one render per loop turn
    if not render_queued then
      render_queued = true
      vim.schedule(render)
    end
  end

  function handle.done()
    finished = true
  end

  function handle.set_title(title)
    if not closed then
      kit.set_title(title)
    end
  end

  function handle.current()
    return not closed and kit.current() or nil
  end

  function handle.marked()
    return kit.marked()
  end

  function handle.refresh()
    if not closed then
      kit.set_items(items, { keep_marks = true })
    end
  end

  function handle.close()
    if closed then
      return
    end
    settled = true
    finish()
    kit.close()
  end

  function handle.is_closed()
    return closed
  end

  function handle.is_done()
    return finished
  end

  if type(opts.items) == "function" then
    local ok, stop = pcall(opts.items, function(batch, last)
      handle.append(batch)
      if last then
        handle.done()
      end
    end)
    if ok and type(stop) == "function" then
      stop_stream = stop
    end
  end
  return handle
end

---@param root string
---@param path string
---@return string
local function relative(root, path)
  local prefix = root:gsub("/+$", "") .. "/"
  if path:sub(1, #prefix) == prefix then
    return path:sub(#prefix + 1)
  end
  return path
end

---@param opts Lib.Pick.FilesOpts
---@param list_opts Lib.Pick.ListOpts
local function open_found(opts, list_opts)
  local on_select = opts.on_select
  local on_cancel = opts.on_cancel
  list_opts.title = list_opts.title or opts.prompt
  list_opts.query = opts.query
  list_opts.on_select = on_select
  list_opts.on_cancel = on_cancel
  list_opts.text = list_opts.text or function(item)
    return item.text or item.file
  end
  return M.list(list_opts)
end

---@param opts Lib.Pick.FilesOpts
function M.files(opts)
  local fast = require("lib.nvim.fs.fast")
  local roots = opts.roots
  if not roots or #roots == 0 then
    roots = { vim.uv.cwd() }
  end
  local matcher
  if opts.glob and opts.glob ~= "" then
    local glob = opts.glob:find("/", 1, true) and opts.glob or ("**/" .. opts.glob)
    matcher = require("lib.nvim.fs.path_glob").compile(glob)
    if not matcher then
      -- neither an empty nor an unfiltered list: no picker, and why
      vim.notify("lib.nvim.pick: invalid glob: " .. opts.glob, vim.log.levels.WARN)
      if opts.on_cancel then
        vim.schedule(opts.on_cancel)
      end
      return
    end
  end
  local cancels = {}
  open_found(opts, {
    items = function(emit)
      local pending = #roots
      for _, root in ipairs(roots) do
        local norm_root = fast.norm(root)
        cancels[#cancels + 1] = fast.list(norm_root, { hidden = opts.hidden }, function(paths)
          local batch = {}
          for _, path in ipairs(paths) do
            local rel = relative(norm_root, path)
            if not matcher or matcher(rel) then
              batch[#batch + 1] = { file = path, text = #roots == 1 and rel or path }
            end
          end
          emit(batch)
        end, function()
          pending = pending - 1
          if pending == 0 then
            emit({}, true)
          end
        end)
      end
      return function()
        for _, cancel in ipairs(cancels) do
          cancel()
        end
      end
    end,
    key = function(item)
      return item.file
    end,
    preview = function(item)
      return { file = item.file }
    end,
  })
end

---@param line string
---@return table|nil
local function parse_vimgrep(line)
  local file, lnum, col, text = line:match("^(.-):(%d+):(%d+):(.*)$")
  if not file then
    return nil
  end
  return {
    file = require("lib.nvim.fs.literal").normalize(file),
    lnum = tonumber(lnum),
    col = tonumber(col),
    text = text,
  }
end
M._parse_vimgrep = parse_vimgrep

---@param opts Lib.Pick.FilesOpts
function M.grep(opts)
  if not require("lib.nvim.cross.executable").installed("rg") then
    vim.notify("lib.nvim.pick: grep needs `rg` without a provider", vim.log.levels.WARN)
    if opts.on_cancel then
      vim.schedule(opts.on_cancel)
    end
    return
  end
  local function run(query)
    if not query or query == "" then
      if opts.on_cancel then
        opts.on_cancel()
      end
      return
    end
    local roots = opts.roots
    if not roots or #roots == 0 then
      roots = { vim.uv.cwd() }
    end
    local argv = { "rg", "--vimgrep", "--no-heading", "--color=never", "--smart-case" }
    if opts.hidden then
      argv[#argv + 1] = "--hidden"
    end
    if opts.glob and opts.glob ~= "" then
      vim.list_extend(argv, { "--glob", opts.glob })
    end
    vim.list_extend(argv, { "-e", query, "--" })
    vim.list_extend(argv, roots)
    local list_opts
    local handle
    local proc
    list_opts = {
      items = function(emit)
        local buffered = ""
        local shown = 0
        proc = require("lib.nvim.cross.executable.start").system(
          require("lib.nvim.cross.executable").argv(argv),
          {
            text = true,
            stdout = function(_, data)
              if not data then
                return
              end
              buffered = buffered .. data
              local batch = {}
              -- the rest is cut off once, after the last line: cutting it per line copies a chunk of a
              -- thousand lines some five hundred times over
              local from = 1
              while true do
                local nl = buffered:find("\n", from, true)
                if not nl then
                  break
                end
                local item = parse_vimgrep((buffered:sub(from, nl - 1):gsub("\r$", "")))
                from = nl + 1
                if item and shown < 5000 then
                  shown = shown + 1
                  batch[#batch + 1] = item
                end
              end
              buffered = buffered:sub(from)
              if #batch > 0 then
                vim.schedule(function()
                  emit(batch)
                end)
              end
            end,
          },
          function()
            vim.schedule(function()
              emit({}, true)
            end)
          end
        )
        return function()
          pcall(proc.kill, proc, 15)
        end
      end,
      key = function(item)
        return item.file .. ":" .. item.lnum .. ":" .. item.col
      end,
      format = function(item)
        return {
          { vim.fn.fnamemodify(item.file, ":t") .. ":" .. item.lnum, "Directory" },
          { "  " .. vim.trim(item.text) },
        }
      end,
      text = function(item)
        return item.file .. " " .. item.text
      end,
      preview = function(item)
        return { file = item.file, line = item.lnum }
      end,
    }
    -- the typed words filter the hits, they do not re-run the search: the query is the search
    opts = vim.tbl_extend("force", opts, { query = nil })
    handle = open_found(opts, list_opts)
    return handle
  end
  if opts.query and opts.query ~= "" then
    run(opts.query)
  else
    vim.ui.input({ prompt = opts.prompt or "Grep: " }, run)
  end
end

--- Builtins that need no engine: name -> { title, items(), confirm(value) }.
---@type table<string, table>
local builtins = {
  buffers = {
    title = "Buffers",
    items = function()
      local out = {}
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[b].buflisted then
          local name = vim.api.nvim_buf_get_name(b)
          out[#out + 1] = { value = b, text = name ~= "" and name or ("[No Name " .. b .. "]") }
        end
      end
      return out
    end,
    confirm = function(value)
      vim.cmd.buffer(value)
    end,
  },
  recent = {
    title = "Recent files",
    items = function()
      local out = {}
      for _, f in ipairs(vim.v.oldfiles or {}) do
        out[#out + 1] = { value = f, text = f }
      end
      return out
    end,
    confirm = function(value)
      require("lib.nvim.buffer.open_literal")(value)
    end,
  },
  command_history = {
    title = "Command history",
    items = function()
      local out = {}
      for i = vim.fn.histnr(":"), 1, -1 do
        local entry = vim.fn.histget(":", i)
        if entry ~= "" then
          out[#out + 1] = { value = entry, text = entry }
        end
      end
      return out
    end,
    confirm = function(value)
      vim.cmd(value)
    end,
  },
  colorschemes = {
    title = "Colorschemes",
    items = function()
      local out = {}
      for _, name in ipairs(vim.fn.getcompletion("", "color")) do
        out[#out + 1] = { value = name, text = name }
      end
      return out
    end,
    confirm = function(value)
      vim.cmd.colorscheme(value)
    end,
  },
}

---@param name string
---@return boolean
function M.has_builtin(name)
  return builtins[name] ~= nil
end

---@return string[]
function M.builtin_names()
  local names = vim.tbl_keys(builtins)
  table.sort(names)
  return names
end

---@param name string
---@param opts Lib.Pick.BuiltinOpts
---@return boolean
function M.builtin(name, opts)
  local def = builtins[name]
  if not def then
    return false
  end
  M.list({
    title = def.title,
    items = def.items(),
    query = opts.query,
    key = function(item)
      return item.value
    end,
    text = function(item)
      return item.text
    end,
    on_select = function(item)
      if opts.on_confirm then
        opts.on_confirm(item.value, item)
      else
        def.confirm(item.value)
      end
    end,
    on_cancel = opts.on_cancel,
  })
  return true
end

return M
