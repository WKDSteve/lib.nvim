---@module 'lib.nvim.cross.powershell'
--- Escaping for text spliced into a PowerShell script, and a script file as the text of `-Command`.
---
--- PowerShell's tokenizer treats not only the ASCII `'` but also U+2018 to
--- U+201B (the typographic single quotes) as single-quote characters, both to
--- open/close a string and as the doubled escape. Doubling only the ASCII one
--- lets a file name such as `it’s.md` close the string early: a parse error at
--- best, injected script text at worst. Prefer handing values over through the
--- environment or an argument; use this where a path has to sit inside the
--- script text.

local M = {}

--- Escape `s` for the inside of a PowerShell `'...'` literal: every quote
--- character (`'` and U+2018 to U+201B) is doubled.
---@param s string
---@return string escaped
function M.escape_single(s)
  -- U+2018..U+201B are the UTF-8 sequences E2 80 98..9B. The local keeps
  -- `gsub`'s match count out of the return values.
  local escaped = s:gsub("'", "''"):gsub("\226\128[\152-\155]", "%0%0")
  return escaped
end

--- The text for `-Command` that runs `script`, the content of a script file that begins with its `param(...)`, with
--- `params`. Text on the command line runs under every execution policy; `-File` is refused where the policy of the
--- machine allows no unsigned script. A command line of Windows ends at 32767 characters.
---@param script string
---@param params { [1]: string, [2]: string|true }[]  Name and value; `true` is a switch.
---@return string
function M.inline(script, params)
  local args = {}
  for _, param in ipairs(params) do
    local value = param[2]
    args[#args + 1] = "-" .. param[1]
    if type(value) == "string" then
      args[#args + 1] = "'" .. M.escape_single(value) .. "'"
    end
  end
  return "& {\n" .. script .. "\n} " .. table.concat(args, " ")
end

return M
