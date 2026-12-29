---@module 'lib.nvim.pick.move'
---The one place with the rules of `on_move` of `lib.nvim.pick.list`. An engine reports the row under its cursor as often
---as it likes, also while it opens and when it is over; the caller is told
---  * only once the caller has the handle: what is reported while the list opens is told in the next step of the
---    event loop, and not at all when the list is over by then,
---  * once per row: not again for the row it knows already, however often the engine sets it,
---  * nil, once, when no row is under the cursor any more: only after a row, and the next row is told again,
---  * nothing after the end of the list, and again from the start when an engine brings it back.

local M = {}

---@class Lib.Pick.Move
---@field opened fun(handle: Lib.Pick.Handle) The list is there: what was reported while it opened is told next.
---@field again fun() An engine has brought the list back.

---The options with an `on_move` that keeps the rules, and callbacks that know the end. Without `on_move` they come back
---as they are, with nil.
---@param opts Lib.Pick.ListOpts
---@return Lib.Pick.ListOpts opts
---@return Lib.Pick.Move|nil
function M.follow(opts)
  local tell = opts.on_move
  if type(tell) ~= "function" then
    return opts, nil
  end
  local there, over = false, false
  local told, last = false, nil ---@type boolean, any
  local waits ---@type { item: any }|nil

  local function report(item)
    if over then
      return
    end
    if not there then
      waits = { item = item }
      return
    end
    if item == nil and not told then
      return
    end
    local key = item
    if item ~= nil and opts.key then
      key = opts.key(item)
    end
    if told and key == last then
      return
    end
    told, last = item ~= nil, key
    local ok, err = pcall(tell, item)
    if not ok then
      vim.notify("lib.nvim.pick: on_move failed: " .. tostring(err), vim.log.levels.WARN)
    end
  end

  ---@param fn function|nil
  ---@return function
  local function ends(fn)
    return function(...)
      over = true
      if fn then
        return fn(...)
      end
    end
  end

  local o = vim.tbl_extend("force", opts, {
    on_move = report,
    on_select = ends(opts.on_select),
    on_cancel = ends(opts.on_cancel),
    on_close = opts.on_close and ends(opts.on_close) or nil,
  })
  if opts.actions then
    o.actions = {}
    for name, action in pairs(opts.actions) do
      local closes = type(action) == "table" and action.fn and action.close ~= false
      o.actions[name] = closes and vim.tbl_extend("force", action, { fn = ends(action.fn) })
        or action
    end
  end

  return o,
    {
      opened = function(handle)
        if type(handle.close) == "function" then
          handle.close = ends(handle.close)
        end
        if not waits then
          there = true
          return
        end
        -- `list` has not returned yet: until it has, the latest report waits
        vim.schedule(function()
          there = true
          report(waits.item)
        end)
      end,
      again = function()
        over, told = false, false
      end,
    }
end

return M
