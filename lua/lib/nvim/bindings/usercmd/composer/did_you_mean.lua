---@module 'lib.nvim.bindings.usercmd.composer.did_you_mean'
--- A typed command line with a mistyped verb or subcommand (`:MDview start`, `:MDView star`) is held
--- back and offered corrected: "Did you mean :MDView start?". Only for verbs built by the composer,
--- only for lines typed on the command line, and only when exactly one candidate is clearly closest.

local registry = require("lib.nvim.bindings.usercmd.composer.registry")
local tree = require("lib.nvim.bindings.usercmd.composer.tree")
local levenshtein = require("lib.lua.strings.distance").levenshtein

local M = {}

--- Switched off by `composer.setup({ did_you_mean = false })`.
M.enabled = true

--- How far a typed word may be from the one meant, by its length.
---@param typed string
---@return integer
local function reach(typed)
  if #typed <= 2 then
    return 0
  elseif #typed <= 4 then
    return 1
  end
  return 2
end

--- Edit distance, with two neighbouring letters swapped counting as one slip.
---@param a string
---@param b string
---@return integer
local function distance(a, b)
  if #a == #b then
    for i = 1, #a - 1 do
      if a:sub(1, i - 1) .. a:sub(i + 1, i + 1) .. a:sub(i, i) .. a:sub(i + 2) == b then
        return a == b and 0 or 1
      end
    end
  end
  return levenshtein(a, b)
end

--- The candidate clearly meant by `typed`: the one closest to it (case ignored), within reach and
--- closer than every other. `nil` otherwise, so a tie is never guessed.
---@param typed string
---@param candidates string[]
---@return string|nil
local function closest(typed, candidates)
  local low = typed:lower()
  local best, best_d, tied = nil, reach(typed) + 1, false
  for _, candidate in ipairs(candidates) do
    local d = distance(low, candidate:lower())
    if d < best_d then
      best, best_d, tied = candidate, d, false
    elseif d == best_d then
      tied = true
    end
  end
  if tied then
    return nil
  end
  return best
end

--- The composer verbs that can be run here and want corrections.
---@return table<string, table> spec_by_name
---@return string[] names
local function verbs()
  local specs, names = {}, {}
  for name, handle in pairs(registry.map()) do
    local spec = handle:spec()
    if spec.did_you_mean ~= false and vim.fn.exists(":" .. name) == 2 then
      specs[name] = spec
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return specs, names
end

--- The corrected form of a command line, `nil` when it needs none or none is certain.
---@param line string
---@return string|nil
function M.suggest(line)
  -- an optional range, the command word, a bang, the rest
  local range, word, bang, rest = line:match("^([%s%d%%%.%$,;'<>%+%-]*)(%a[%w]*)(!?)(.*)$")
  if not word or (rest ~= "" and not rest:match("^%s")) then
    return nil
  end

  local specs, names = verbs()
  local full = vim.fn.fullcommand(word)
  local name = full
  if full == "" then
    name = closest(word, names)
  end
  local spec = name and specs[name]
  if not spec then
    return nil
  end

  -- Walk the subcommands; a word that names none of a group's children is corrected.
  local node = tree.build(spec.routes or {}, spec.families)
  local fixed = false
  local out, pos = {}, 1
  while true do
    local from, to, token = rest:find("(%S+)", pos)
    if not token or token == "|" then
      break
    end
    local child = node.children[token]
    if not child then
      -- a route here takes the word as its argument
      if node.route or token:sub(1, 1) == "-" or vim.tbl_isempty(node.children) then
        break
      end
      local meant = closest(token, tree.child_keys(node))
      if not meant then
        return nil
      end
      out[#out + 1] = rest:sub(pos, from - 1) .. meant
      child, fixed = node.children[meant], true
    else
      out[#out + 1] = rest:sub(pos, to)
    end
    node, pos = child, to + 1
  end

  if not fixed and full ~= "" then
    return nil
  end
  return range .. name .. bang .. table.concat(out) .. rest:sub(pos)
end

--- Ask whether `fixed` was meant. A field, so a test can answer.
---@param fixed string
---@param on_answer fun(yes: boolean)
function M.ask(fixed, on_answer)
  require("lib.nvim.ui.dialog").confirm({
    question = ("Did you mean :%s?"):format(vim.trim(fixed)),
    on_answer = on_answer,
  })
end

local function on_leave()
  if not M.enabled or vim.v.event.abort then
    return
  end
  local typed = vim.fn.getcmdline()
  local ok, fixed = pcall(M.suggest, typed)
  if not ok or not fixed then
    return
  end
  -- `vim.v.event` is a copy in Lua; only the Vim side can change it.
  vim.cmd("let v:event.abort = v:true")
  vim.schedule(function()
    vim.fn.histadd(":", typed)
    M.ask(fixed, function(yes)
      if yes == true then
        vim.fn.histadd(":", fixed)
        vim.api.nvim_feedkeys(":" .. fixed .. "\r", "n", false)
      end
    end)
  end)
end

local attached = false

--- Start listening, once per session.
function M.attach()
  if attached then
    return
  end
  attached = true
  vim.api.nvim_create_autocmd("CmdlineLeave", {
    group = vim.api.nvim_create_augroup("LibComposerDidYouMean", { clear = true }),
    pattern = ":",
    desc = "composer: offer the command meant by a mistyped one",
    callback = on_leave,
  })
end

return M
