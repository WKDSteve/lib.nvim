---@module 'lib.nvim.anonymize.placeholders'
--- The `[...]` placeholders the passes write: counting them and finding them in a line.

local M = {}

local PLACEHOLDER_PATTERNS = {
  "%[Person %d+%]",
  "%[E%-Mail%]",
  "%[S%-User%]",
  "%[Telefon%]",
  "%[Arbeitszeit%]",
  "%[Account%]",
  "%[Contact%]",
  "%[Opened by%]",
  "%[Host%]",
  "%[User%]",
  "%[IP%]",
  "%[MAC%]",
  "%[Workspace%]",
  "%[Anhang %d+%]",
}

--- How many anonymization placeholders `text` still holds.
---@param text string
---@return integer
function M.count(text)
  local n = 0
  for _, pattern in ipairs(PLACEHOLDER_PATTERNS) do
    n = n + select(2, text:gsub(pattern, ""))
  end
  return n
end

--- Where the placeholders stand in one line, for a view that highlights what was replaced: `{ start, finish }`
--- pairs, 0-based byte columns with `finish` exclusive, sorted and never overlapping. `extra_labels` are
--- placeholder names of the caller ("Account" finds `[Account]`).
---@param line string
---@param extra_labels? string[]
---@return { [1]: integer, [2]: integer }[]
function M.spans(line, extra_labels)
  local patterns = vim.list_extend({}, PLACEHOLDER_PATTERNS)
  for _, label in ipairs(extra_labels or {}) do
    patterns[#patterns + 1] = "%[" .. vim.pesc(label) .. "%]"
  end
  local found = {}
  for _, pattern in ipairs(patterns) do
    local from = 1
    while true do
      local s, e = line:find(pattern, from)
      if not s then
        break
      end
      found[#found + 1] = { s - 1, e }
      from = e + 1
    end
  end
  table.sort(found, function(a, b)
    return a[1] < b[1]
  end)
  -- A built-in pattern and a configured label can name the same placeholder.
  local spans = {}
  for _, span in ipairs(found) do
    local last = spans[#spans]
    if not last or span[1] >= last[2] then
      spans[#spans + 1] = span
    end
  end
  return spans
end

return M
