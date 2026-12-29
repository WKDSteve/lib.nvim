---@module 'lib.nvim.pick.fake'
---The official stand-in for a provider in specs: it records every call and answers on request.
---Use `require("lib.nvim.pick").testing.fake()`; `restore()` puts the previous provider back.

local M = {}

---@param pick table  # lib.nvim.pick
---@return Lib.Pick.Fake
function M.new(pick)
  local fake = { calls = {} } ---@type table
  local name = "fake-" .. (tostring(fake):gsub("[^%w]", ""))
  fake.name = name

  local there = {} ---@type table<string, boolean|string>

  ---Say which engines are there (default: all): `fake:engines({ telescope = "not installed" })`.
  ---@param state table<string, boolean|string>
  function fake:engines(state)
    there = state
  end

  ---@param op string
  ---@param opts table
  ---@param args any[]
  local function record(op, opts, args)
    local call = { op = op, opts = opts, args = args, done = false }
    fake.calls[#fake.calls + 1] = call
    return call
  end

  ---The latest call that still waits for an answer.
  ---@param ops? string[]
  ---@return table|nil
  local function pending(ops)
    for i = #fake.calls, 1, -1 do
      local call = fake.calls[i]
      if not call.done and (not ops or vim.tbl_contains(ops, call.op)) then
        return call
      end
    end
    return nil
  end

  local provider = {
    location = true,
    on_move = true,
    serves = function(engine)
      local state = there[engine]
      if state == nil or state == true then
        return true
      end
      return false, state or "not installed"
    end,
    select = function(items, opts, on_choice)
      local call = record("select", opts, { items })
      call.on_choice = on_choice
    end,
    files = function(opts)
      local call = record("files", opts, {})
      call.on_select, call.on_cancel = opts.on_select, opts.on_cancel
    end,
    grep = function(opts)
      local call = record("grep", opts, {})
      call.on_select, call.on_cancel = opts.on_select, opts.on_cancel
    end,
    smart = function(opts)
      local call = record("smart", opts, {})
      call.on_select, call.on_cancel = opts.on_select, opts.on_cancel
    end,
    builtin = function(builtin_name, opts)
      local call = record("builtin", opts, { builtin_name })
      call.on_select, call.on_cancel = opts.on_confirm, opts.on_cancel
      return true
    end,
    list = function(opts)
      local call = record("list", opts, {})
      call.on_select, call.on_cancel = opts.on_select, opts.on_cancel
      local items = type(opts.items) == "table" and vim.list_slice(opts.items) or {}
      local handle = {
        title = opts.title,
        closed = false,
        finished = false,
      }
      function handle.set_items(new_items)
        items = vim.list_slice(new_items or {})
        handle.items = items
      end
      function handle.append(batch)
        vim.list_extend(items, batch or {})
        handle.items = items
      end
      function handle.done()
        handle.finished = true
      end
      function handle.set_title(title)
        handle.title = title
      end
      function handle.current()
        return items[1]
      end
      function handle.marked()
        return {}
      end
      function handle.refresh() end
      function handle.close()
        handle.closed = true
        call.done = true
      end
      function handle.is_closed()
        return handle.closed
      end
      handle.items = items
      call.handle = handle
      return handle
    end,
  }

  ---Answer the latest `select`: `on_choice(items[idx], idx)`.
  ---@param idx integer
  function fake:choose(idx)
    local call = assert(pending({ "select" }), "pick fake: no select waits for an answer")
    call.done = true
    call.on_choice(call.args[1][idx], idx)
  end

  ---Answer the latest open call with `item`.
  ---@param item any
  function fake:pick(item)
    local call = assert(
      pending({ "list", "files", "grep", "smart", "builtin" }),
      "pick fake: nothing waits for an answer"
    )
    call.done = true
    call.on_select(item, { current = item, marked = {}, items = { item } })
  end

  ---Put the cursor of the latest list on `item`: `on_move(item)`.
  ---@param item any|nil nil: nothing matches what is typed
  function fake:move(item)
    local call = assert(pending({ "list" }), "pick fake: no list waits for an answer")
    if call.opts.on_move then
      call.opts.on_move(item)
    end
  end

  ---End the latest list as a key of an engine does that opens the place of a row: `on_cancel(how)`. Opens nothing.
  ---@param how string  `"split"`, `"vsplit"`, `"tab"`, `"quickfix"`, ...
  function fake:leave(how)
    local call = assert(pending({ "list" }), "pick fake: no list waits for an answer")
    assert(
      call.opts.location,
      "pick fake: this list has no `location`, such a key does nothing in it"
    )
    call.done = true
    if call.on_cancel then
      call.on_cancel(how)
    end
  end

  ---Bring the latest list back as an engine does (`:Telescope resume`): it waits for an answer again.
  ---@return boolean again  false: it is over for good (no `location`, closed or replaced by its caller, ...)
  ---@return string|nil why  what the user would be told, when that is not "answered already"
  function fake:resume()
    for i = #fake.calls, 1, -1 do
      local call = fake.calls[i]
      if call.op == "list" then
        assert(call.done, "pick fake: this list still waits for an answer")
        local callbacks, why
        if call.opts.resumed then
          callbacks, why = call.opts.resumed()
        end
        if not callbacks then
          return false, why
        end
        call.done = false
        call.on_select, call.on_cancel = callbacks.on_select, callbacks.on_cancel
        return true
      end
    end
    error("pick fake: there was no list")
  end

  ---Cancel the latest open call.
  function fake:cancel()
    local call = assert(pending(), "pick fake: nothing waits for an answer")
    call.done = true
    if call.op == "select" then
      call.on_choice(nil, nil)
    elseif call.on_cancel then
      call.on_cancel()
    end
  end

  function fake:restore()
    pick.unregister(name)
  end

  pick.register(name, provider)
  return fake
end

return M
