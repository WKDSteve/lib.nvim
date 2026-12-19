---@module 'lib.nvim.ui.statusline.provider'
--- The statusline provider contract of the plugins with a `statusline.lua`, written down and checkable.
---
--- A provider is a module with `status(buf?) -> string` (a statusline string, `""` when there is
--- nothing to show, never an error, also before the plugin's `setup`), an optional
--- `invalidate(buf?)` and a `lualine_component` function. `check` holds a module to that, for a
--- plugin's own spec. It is not the badge of `lib.nvim.ui.statusline`, which pins text to one window.

local M = {}

---@param module any
---@param name string
---@return string|nil problem
local function function_field(module, name)
  if type(module[name]) ~= "function" then
    return ("%s must be a function, got %s"):format(name, type(module[name]))
  end
end

---Hold a provider module to the contract.
---@param module any the provider module (`require("<plugin>.statusline")`)
---@return boolean ok
---@return string[] problems one line per violation; empty when `ok`
function M.check(module)
  if type(module) ~= "table" then
    return false, { "provider must be a table, got " .. type(module) }
  end

  local problems = {}
  local function add(problem)
    problems[#problems + 1] = problem
  end

  add(function_field(module, "status"))
  add(function_field(module, "lualine_component"))
  if module.invalidate ~= nil then
    add(function_field(module, "invalidate"))
  end

  if type(module.status) == "function" then
    for _, arg in ipairs({ "none", "current", "invalid" }) do
      local ok, result
      if arg == "none" then
        ok, result = pcall(module.status)
      elseif arg == "current" then
        ok, result = pcall(module.status, vim.api.nvim_get_current_buf())
      else
        ok, result = pcall(module.status, -1)
      end
      if not ok then
        add(("status(%s) raised: %s"):format(arg, tostring(result)))
      elseif type(result) ~= "string" then
        add(("status(%s) must return a string, got %s"):format(arg, type(result)))
      end
    end
  end

  return #problems == 0, problems
end

return M
