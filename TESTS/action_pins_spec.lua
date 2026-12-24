-- TESTS/action_pins_spec.lua -- every foreign GitHub Action is pinned to a full commit SHA.

--- The `uses:` references of one workflow or action file that break the rule.
--- A foreign action (not actions/*, not WKDSteve/*, not a local "./" one) has to name a full
--- 40 digit commit SHA and carry the tag it came from as a comment: a tag or a branch can be
--- moved by the owner of the action.
---@param text string
---@return string[] bad # "<line>: <reference>"
---@return integer foreign # how many foreign references were looked at
local function scan(text)
  local bad, foreign, n = {}, 0, 0
  for line in (text:gsub("\r", "") .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    local rest = line:match("^%s*%-?%s*{?%s*[\"']?uses[\"']?%s*:%s*(.*)$")
      or line:match("^%s*%-?%s*{.-,%s*[\"']?uses[\"']?%s*:%s*(.*)$")
    local ref, tail
    if rest then
      ref, tail = rest:match("^[\"']?([^%s\"'#,}]+)[\"']?(.*)$")
    end
    local owner = ref and (ref:match("^([^/]+)/") or ""):lower()
    if ref and ref:sub(1, 2) ~= "./" and owner ~= "actions" and owner ~= "wkdsteve" then
      foreign = foreign + 1
      local pin = ref:match("^docker://.+@sha256:(%x+)$")
      local want = 64
      if not ref:match("^docker://") then
        pin, want = ref:match("@(%x+)$"), 40
      end
      if not (pin and #pin == want and tail:match("#%s*%S")) then
        bad[#bad + 1] = ("%d: %s"):format(n, ref)
      end
    end
  end
  return bad, foreign
end

--- Proves that the detector finds something: a check that reports nothing is worth nothing
--- without a case it has to report.
local function self_test()
  local sha = ("a"):rep(40)
  local bad, foreign = scan(table.concat({
    "      - uses: someone/tag@v1",
    "        uses: someone/branch@stable # stable",
    "      - uses: someone/short@abc1234 # v1",
    "      - uses: someone/uncommented@" .. sha,
    '      - { name: x, uses: "someone/flow@v2" }',
    "      - uses: docker://alpine:3",
    "      - uses: someone/pinned@" .. sha .. " # v1",
    "      - uses: actions/checkout@v5",
    "      - uses: WKDSteve/thing@main",
    "      - uses: ./.github/actions/local",
    "      # - uses: someone/commented@v1",
  }, "\n"))
  assert(#bad == 6, "the detector reports " .. #bad .. " of the 6 unpinned samples")
  assert(foreign == 7, "the detector sees " .. foreign .. " of the 7 foreign samples")
end

--- Every workflow and composite action file of the repository.
---@param root string
---@return string[]
local function action_files(root)
  local files = {}
  for _, pattern in ipairs({
    ".github/workflows/*.yml",
    ".github/workflows/*.yaml",
    ".github/actions/**/action.yml",
    ".github/actions/**/action.yaml",
    "action.yml",
    "action.yaml",
  }) do
    vim.list_extend(files, vim.fn.glob(root .. "/" .. pattern, true, true))
  end
  return files
end

---@param root string
local function check(root)
  self_test()
  local problems, foreign = {}, 0
  for _, path in ipairs(action_files(root)) do
    local f = assert(io.open(path, "rb"))
    local bad, seen = scan(f:read("*a"))
    f:close()
    foreign = foreign + seen
    for _, entry in ipairs(bad) do
      problems[#problems + 1] = vim.fs.normalize(path):sub(#root + 2) .. ":" .. entry
    end
  end
  assert(foreign > 0, "no foreign action found below " .. root .. ": the check looked at nothing")
  assert(
    #problems == 0,
    "foreign actions have to be pinned as owner/repo@<40 digit SHA> # <tag>:\n  "
      .. table.concat(problems, "\n  ")
  )
end

return function(H)
  local root = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))
  local passed, err = pcall(check, root)
  H.ok(passed, tostring(err))
end
