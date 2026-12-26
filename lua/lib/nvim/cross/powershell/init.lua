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

--- The line a script of lib.nvim prints first. A script that ends without success and without it never ran.
M.STARTED = "LIB_PS_STARTED"

--- Whether `stdout` of a script of lib.nvim shows that it started. This does not depend on the wording or the language
--- of an error.
---@param stdout string|nil
---@return boolean
function M.started(stdout)
  return (stdout or ""):find(M.STARTED, 1, true) ~= nil
end

--- Whether `stderr` of `powershell -File <script>` names the execution policy as the reason. lib.nvim does not pass
--- `-ExecutionPolicy Bypass`, so under `Restricted` or `AllSigned` this is what happens. Windows PowerShell wraps its
--- error text at the width of the console, also inside a word, so the line breaks are taken out first. Only for the
--- text of a message: whether the script ran says `started`.
---@param stderr string|nil
---@return boolean
function M.is_policy_refusal(stderr)
  local text = (stderr or ""):gsub("[\r\n]+", "")
  return text:find("about_Execution_Policies", 1, true) ~= nil
    or text:find("PSSecurityException", 1, true) ~= nil
    or text:find("FullyQualifiedErrorId%s*:%s*UnauthorizedAccess%f[^%a,]") ~= nil
end

return M
