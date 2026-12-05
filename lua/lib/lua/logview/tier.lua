---@module 'lib.lua.logview.tier'
--- How strongly a line carries a failure, by its words: the reading copy's
--- `]e`/`]w` for formats that write no level, the condensing of `:Case ki logs`
--- (`casedesk.logs.condense`) and casedesk-web read it from here.
---
--- Pure.

local M = {}

--- Lines that carry the failure, strongest first. Plain substrings, lowercase.
---@type string[][]
M.TIERS = {
  { "error", "exception", "fatal", "crash", "unhandled", "fail", "panic", "traceback" },
  { "warn", "timeout", "timed out", "denied", "refused", "invalid", "cannot ", "could not" },
}

--- How strongly a line carries a failure: 1 (error words), 2 (warning words, an
--- HRESULT-like `0x…`) or nil when the line is unremarkable.
---@param line string
---@return integer|nil tier
function M.of(line)
  local lower = line:lower()
  for tier, words in ipairs(M.TIERS) do
    for _, word in ipairs(words) do
      if lower:find(word, 1, true) then
        return tier
      end
    end
  end
  if lower:find("0x%x%x%x%x%x%x%x%x") then
    return 2
  end
  return nil
end

return M
