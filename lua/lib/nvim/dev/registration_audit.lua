---@module 'lib.nvim.dev.registration_audit'
--- Which registrations does the source declare, and which does the editor hold? For APIs that register something by
--- name: user commands, keymaps and diagnostic handlers (autocmds: debugging.nvim's `autocmds` audit does the same
--- with more detail).
---@description
--- The static side is a Tree-sitter scan of the Lua files under a root; the live side asks the editor. A call whose
--- name is not a string literal cannot be matched and is listed as `dynamic`.
---
--- The comparison says two things. `missing`: declared in the files, not registered now (never ran, lazy-loaded,
--- removed again, or registered for one buffer). `unknown`: registered, declared nowhere under the root; for commands
--- and keymaps that is mostly other plugins, so scan the root that holds what you expect to see.

local collect_recursive = require("lib.nvim.fs.collect_recursive")
local fs_literal = require("lib.nvim.fs.literal")

local M = {}

---@class Lib.Dev.RegistrationSite
---@field key string|nil  The registered name; nil when it is not a literal in the source.
---@field file string
---@field line integer

---@class Lib.Dev.RegistrationKind
---@field calls table<string, fun(args: TSNode[], text: fun(node: TSNode): string|nil): string[]>  # keys per call, by the called name
---@field assigns? string  # prefix of an assignment target that registers (`vim.diagnostic.handlers.`)
---@field live fun(): string[]

--- The value of a string literal; nil for anything else.
---@param node TSNode|nil
---@param text fun(node: TSNode): string|nil
---@return string|nil
local function literal(node, text)
  if not node or node:type() ~= "string" then
    return nil
  end
  local raw = text(node) or ""
  return raw:match('^"(.*)"$') or raw:match("^'(.*)'$") or raw:match("^%[=*%[(.*)%]=*%]$")
end

--- A keymap's key: mode and the lhs as the editor stores it.
---@param mode string
---@param lhs string
---@return string
local function map_key(mode, lhs)
  local leader = vim.g.mapleader or "\\"
  local localleader = vim.g.maplocalleader or "\\"
  lhs = lhs:gsub("<[Ll]eader>", function()
    return leader
  end)
  lhs = lhs:gsub("<[Ll]ocal[Ll]eader>", function()
    return localleader
  end)
  return mode .. " " .. vim.fn.keytrans(vim.keycode(lhs))
end

---@param modes TSNode|nil
---@param lhs TSNode|nil
---@param text fun(node: TSNode): string|nil
---@return string[]
local function map_keys(modes, lhs, text)
  local name = literal(lhs, text)
  if not name or not modes then
    return {}
  end
  local list = {}
  if modes:type() == "table_constructor" then
    for field in modes:iter_children() do
      if field:type() == "field" then
        list[#list + 1] = literal(field:named_child(0), text)
      end
    end
  else
    list[1] = literal(modes, text)
  end
  local out = {}
  for _, mode in ipairs(list) do
    out[#out + 1] = map_key(mode == "" and "n" or mode, name)
  end
  return out
end

---@type table<string, Lib.Dev.RegistrationKind>
M.KINDS = {
  usercmd = {
    calls = {
      nvim_create_user_command = function(args, text)
        return { literal(args[1], text) }
      end,
      nvim_buf_create_user_command = function(args, text)
        return { literal(args[2], text) }
      end,
    },
    live = function()
      return vim.tbl_keys(vim.api.nvim_get_commands({}))
    end,
  },
  keymap = {
    calls = {
      ["vim.keymap.set"] = function(args, text)
        return map_keys(args[1], args[2], text)
      end,
      nvim_set_keymap = function(args, text)
        return map_keys(args[1], args[2], text)
      end,
    },
    live = function()
      local out = {}
      for _, mode in ipairs({ "n", "i", "v", "x", "s", "o", "c", "t" }) do
        for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
          out[#out + 1] = map_key(mode, map.lhs)
        end
      end
      return out
    end,
  },
  diagnostic = {
    calls = {},
    assigns = "vim.diagnostic.handlers",
    live = function()
      return vim.tbl_keys(vim.diagnostic.handlers)
    end,
  },
}

---@param path string
---@param kind Lib.Dev.RegistrationKind
---@param sites Lib.Dev.RegistrationSite[]
local function scan_file(path, kind, sites)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return
  end
  local source = table.concat(lines, "\n")
  local parsed, parser = pcall(vim.treesitter.get_string_parser, source, "lua")
  if not parsed then
    return
  end
  ---@param node TSNode
  local function text(node)
    return vim.treesitter.get_node_text(node, source)
  end
  ---@param node TSNode
  ---@param key string|nil
  local function add(node, key)
    sites[#sites + 1] = { key = key, file = path, line = (node:start()) + 1 }
  end

  ---@param node TSNode
  local function visit(node)
    if node:type() == "function_call" then
      local called = node:field("name")[1]
      local full = called and text(called) or ""
      local read = kind.calls[full] or kind.calls[full:match("([%w_]+)$") or ""]
      local arguments = read and node:field("arguments")[1]
      if read and arguments then
        local args = {}
        for child in arguments:iter_children() do
          if child:named() and child:type() ~= "comment" then
            args[#args + 1] = child
          end
        end
        local keys = read(args, text)
        if #keys == 0 then
          add(node, nil)
        end
        for _, key in ipairs(keys) do
          add(node, key)
        end
      end
    elseif kind.assigns and node:type() == "variable_list" then
      for target in node:iter_children() do
        if target:named() then
          local full = text(target) or ""
          if full:sub(1, #kind.assigns) == kind.assigns then
            local rest = full:sub(#kind.assigns + 1)
            local key = rest:match("^%.([%w_]+)$")
              or rest:match('^%["([^"]+)"%]$')
              or rest:match("^%['([^']+)'%]$")
            if key or rest:sub(1, 1) == "[" then
              add(node, key)
            end
          end
        end
      end
    end
    for child in node:iter_children() do
      visit(child)
    end
  end
  visit(parser:parse()[1]:root())
end

--- The registration sites of one kind in the Lua files under `root`.
---@param root string
---@param kind_name "usercmd"|"keymap"|"diagnostic"
---@return Lib.Dev.RegistrationSite[] sites  In file and line order.
function M.scan(root, kind_name)
  local kind = assert(M.KINDS[kind_name], "unknown registration kind: " .. tostring(kind_name))
  -- not `globpath`: it expands `$NAME` in `root` (no escape for that on Windows)
  root = fs_literal.home(root):gsub("\\", "/"):gsub("/+$", "")
  local files = collect_recursive.files_with_ext(root, { "lua" }, { dirs = {}, hidden = false })
  table.sort(files)
  local sites = {}
  for _, path in ipairs(files) do
    scan_file(path, kind, sites)
  end
  return sites
end

---@class Lib.Dev.RegistrationReport
---@field matched Lib.Dev.RegistrationSite[]
---@field missing Lib.Dev.RegistrationSite[]  # declared, not registered now
---@field dynamic Lib.Dev.RegistrationSite[]  # the name is not a literal
---@field unknown string[]                    # registered, declared nowhere under the root

--- Compare the sites of `scan` with what is registered.
---@param sites Lib.Dev.RegistrationSite[]
---@param live string[]
---@return Lib.Dev.RegistrationReport
function M.compare(sites, live)
  local registered, declared = {}, {}
  for _, key in ipairs(live) do
    registered[key] = true
  end
  local report = { matched = {}, missing = {}, dynamic = {}, unknown = {} }
  for _, site in ipairs(sites) do
    if not site.key then
      report.dynamic[#report.dynamic + 1] = site
    else
      declared[site.key] = true
      local into = registered[site.key] and report.matched or report.missing
      into[#into + 1] = site
    end
  end
  for key in pairs(registered) do
    if not declared[key] then
      report.unknown[#report.unknown + 1] = key
    end
  end
  table.sort(report.unknown)
  return report
end

--- Scan `root` and compare with the editor as it is now.
---@param root string
---@param kind_name "usercmd"|"keymap"|"diagnostic"
---@return Lib.Dev.RegistrationReport
function M.audit(root, kind_name)
  return M.compare(M.scan(root, kind_name), M.KINDS[kind_name].live())
end

return M
