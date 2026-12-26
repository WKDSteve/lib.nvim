---@module 'lib.nvim.cross.powershell'
--- Escaping for text spliced into a PowerShell script, and telling a refusal of the execution policy.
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

--- Whether `stderr` of `powershell -File <script>` says that the execution policy refused the script. lib.nvim does
--- not pass `-ExecutionPolicy Bypass`, so under `Restricted` or `AllSigned` this is what happens. The id of Windows
--- PowerShell and the help topic every version names are the same in every language.
---@param stderr string|nil
---@return boolean
function M.is_policy_refusal(stderr)
  stderr = stderr or ""
  return stderr:find("about_Execution_Policies", 1, true) ~= nil
    or stderr:find("PSSecurityException", 1, true) ~= nil
end

return M
