-- TESTS/action_pins_spec.lua -- every foreign GitHub Action is pinned to a full commit SHA.

--- The `uses:` references of one workflow or action file that break the rule.
--- A foreign action (not actions/*, not WKDSteve/*, not a local "./" one) has to name a full
--- 40 digit commit SHA and carry the tag it came from as a comment: a tag or a branch can be
--- moved by the owner of the action.
---
--- Not a YAML parser, so it fails closed: a `uses:` whose value is not on the same line is
--- reported. A `uses` key counts at the start of a line and after `{`, `[` or `,` (flow style).
---@param text string
---@return string[] bad # "<line>: <reference>"
---@return integer foreign # how many foreign references were looked at
---@return string[] locals # the local ("./") references
local function scan(text)
  local bad, foreign, locals, n = {}, 0, {}, 0

  --- A line split where its comment starts: a `#` at the start or after a space, outside quotes.
  local function split_comment(line)
    local quote
    for i = 1, #line do
      local c = line:sub(i, i)
      local before = i == 1 and " " or line:sub(i - 1, i - 1)
      if quote then
        if c == quote then
          quote = nil
        end
      elseif (c == '"' or c == "'") and before:match("[%s{%[,:]") then
        quote = c
      elseif c == "#" and before:match("%s") then
        return line:sub(1, i - 1), line:sub(i)
      end
    end
    return line, ""
  end

  local function look(rest, comment)
    local ref = rest:match("^[\"']?([^%s\"',{}%[%]]+)")
    if ref and ref:sub(1, 2) == "./" then
      locals[#locals + 1] = ref
      return
    end
    local owner = ref and (ref:match("^([^/]+)/") or ""):lower()
    if owner == "actions" or owner == "wkdsteve" then
      return
    end
    foreign = foreign + 1
    if not ref then
      bad[#bad + 1] = ("%d: uses: without a value on the same line"):format(n)
      return
    end
    local pin = ref:match("^docker://.+@sha256:(%x+)$")
    local want = 64
    if not ref:match("^docker://") then
      pin, want = ref:match("@(%x+)$"), 40
    end
    if not (pin and #pin == want and comment:match("^#%s*%S")) then
      bad[#bad + 1] = ("%d: %s"):format(n, ref)
    end
  end

  for line in (text:gsub("\r", "") .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    local code, comment = split_comment(line)
    -- an anchor in front of the key ("- &name uses:") does not change the key
    code = code:gsub("([%s%-{%[,])&[^%s,{}%[%]]+%s+", "%1")
    local from = 1
    while true do
      local first, last = code:find("[\"']?uses[\"']?%s*:", from)
      if not first then
        break
      end
      local head = code:sub(1, first - 1)
      if head:match("^[%s%-]*$") or head:match("[{%[,]%s*$") then
        look((code:sub(last + 1):gsub("^%s+", "")), comment)
      end
      from = last + 1
    end
  end
  return bad, foreign, locals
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

--- All unpinned references of a repository. A local action can live in any folder, so the
--- "./" references are followed.
---@param root string
---@return string[] problems # "<file>:<line>: <reference>"
---@return integer foreign
local function inspect(root)
  local queue, seen, problems, foreign = {}, {}, {}, 0
  local function add(path)
    path = vim.fs.normalize(path)
    if not seen[path] and vim.fn.filereadable(path) == 1 then
      seen[path] = true
      queue[#queue + 1] = path
    end
  end
  for _, path in ipairs(action_files(root)) do
    add(path)
  end
  local i = 1
  while queue[i] do
    local path = queue[i]
    i = i + 1
    local f = assert(io.open(path, "rb"))
    local bad, count, locals = scan(f:read("*a"))
    f:close()
    foreign = foreign + count
    for _, entry in ipairs(bad) do
      problems[#problems + 1] = path:sub(#root + 2) .. ":" .. entry
    end
    for _, ref in ipairs(locals) do
      local target = (root .. "/" .. ref:sub(3)):gsub("/+$", "")
      if target:match("%.ya?ml$") then
        add(target)
      else
        add(target .. "/action.yml")
        add(target .. "/action.yaml")
      end
    end
  end
  return problems, foreign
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
    "      - uses:",
    "          someone/next-line@v1",
    "    steps: [{ uses: someone/flow-list@v1 }]",
    "        name: x, uses: someone/flow-continued@v1 }",
    "      - &step uses: someone/anchored@v1",
    "      - name: x # see, uses: someone/in-a-comment@v1",
  }, "\n"))
  assert(#bad == 10, "the detector reports " .. #bad .. " of the 10 unpinned samples")
  assert(foreign == 11, "the detector sees " .. foreign .. " of the 11 foreign samples")

  local dir = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(dir .. "/.github/workflows", "p")
  vim.fn.mkdir(dir .. "/tools/act", "p")
  vim.fn.writefile({ "      - uses: ./tools/act" }, dir .. "/.github/workflows/ci.yml")
  vim.fn.writefile({ "    - uses: someone/nested@v1" }, dir .. "/tools/act/action.yml")
  local problems = inspect(dir)
  vim.fn.delete(dir, "rf")
  assert(
    #problems == 1 and problems[1]:find("tools/act/action.yml:1:", 1, true),
    "a local action outside .github/actions is not looked at: " .. vim.inspect(problems)
  )
end

---@param root string
local function check(root)
  self_test()
  local problems, foreign = inspect(root)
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
