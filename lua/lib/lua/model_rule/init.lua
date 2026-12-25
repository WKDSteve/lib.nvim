---@module 'lib.lua.model_rule'
--- What a person wrote about AI models in plain words ("prefer Opus, no Fable", "momentan alles auf Sonnet"), read as
--- a rule. Pure Lua, no model is asked, the same text always gives the same rule.
---
--- A fixed list of words (German and English) is all there is: a part of the text needs one instruction (off, only,
--- prefer) and at least one model. Any other word makes the whole part unread: it is reported and never half applied,
--- so "Opus nur für Oberflächen" does not become "only Opus". A model that an unread part wants off or alone is not
--- started without asking.
---
--- Models are named by their family (`fable`, `opus`, `sonnet`, `haiku`, `gpt`, `gemini`, `local`), never by a version.
--- The file the text lives in is `lib.nvim.model_rule`. ai-desktop reads the same text in C++; both sides are held to
--- `TESTS/fixtures/model_rule_cases.json`.
---
---```lua
--- local model_rule = require("lib.lua.model_rule")
---
--- local rule = model_rule.parse("bevorzugt Opus, kein Fable")
--- rule.off, rule.prefer                                 --> { "fable" }, { "opus" }
--- model_rule.decide(rule, model_rule.family("claude-fable-5-2"))  --> "off", "off"
--- model_rule.choose(rule, { default = "claude-fable-5-2" })       --> "opus", "prefer"
---```
---@see lib.nvim.model_rule

require("lib.lua.model_rule.@types")

local M = {}

---Every family, in the order lists are given in.
---@type Lib.ModelRule.Family[]
M.FAMILIES = { "fable", "opus", "sonnet", "haiku", "gpt", "gemini", "local" }

local CLAUDE = { "fable", "opus", "sonnet", "haiku" }

-- What the word "cloud" names. A model of no known family runs there as well, see `M.decide`.
local CLOUD = { "fable", "opus", "sonnet", "haiku", "gpt", "gemini" }

-- What `choose` takes when nothing else names a family that is allowed.
local FALLBACK = { "opus", "sonnet", "haiku", "fable" }

---@type table<string, Lib.ModelRule.Family[]>
local MODELS = {
  claude = CLAUDE,
  anthropic = CLAUDE,
  gpt = { "gpt" },
  chatgpt = { "gpt" },
  openai = { "gpt" },
  gemini = { "gemini" },
  google = { "gemini" },
  ollama = { "local" },
  ["local"] = { "local" },
  lokal = { "local" },
  lokale = { "local" },
  lokales = { "local" },
  lokalen = { "local" },
  lokaler = { "local" },
}
for _, name in ipairs(CLAUDE) do
  MODELS[name] = { name }
end

---@param words string
---@param value any
---@param into table<string, any>
local function add(words, value, into)
  for word in words:gmatch("%S+") do
    into[word] = value
  end
end
add(
  "cloud cloud-modell cloud-modelle cloud-modellen cloudmodell cloudmodelle cloudmodellen",
  CLOUD,
  MODELS
)
add("cloud-model cloud-models", CLOUD, MODELS)

---@type table<string, "off"|"only"|"prefer">
local DIRECTIVES = {}
add(
  "kein keine keinen keinem keiner ohne nicht nie niemals aus gesperrt verboten weder",
  "off",
  DIRECTIVES
)
add("no without not never off neither banned forbidden", "off", DIRECTIVES)
add("nichts nothing", "off", DIRECTIVES)
add(
  "nur alles alle ausschließlich ausschliesslich only everything all exclusively",
  "only",
  DIRECTIVES
)
add("bevorzugt bevorzuge bevorzugen lieber möglichst moeglichst", "prefer", DIRECTIVES)
add("prefer preferred preferably", "prefer", DIRECTIVES)

---Two words that are one instruction, looked up before the single words.
---@type table<string, "off"|"only"|"prefer">
local PHRASES = {
  ["am liebsten"] = "prefer",
  ["nichts außer"] = "only",
  ["nichts ausser"] = "only",
  ["nothing except"] = "only",
  ["alles außer"] = "off",
  ["alles ausser"] = "off",
  ["alles ohne"] = "off",
  ["alle außer"] = "off",
  ["alle ausser"] = "off",
  ["everything except"] = "off",
  ["everything but"] = "off",
  ["all except"] = "off",
  ["all but"] = "off",
}

---Words without a meaning of their own. None of them limits a rule: a time or a purpose ("bis Montag", "für
---Oberflächen") is not here on purpose, a part that has one is unread.
---@type table<string, true>
local FILLER = {}
add(
  "momentan gerade aktuell derzeit zurzeit jetzt vorerst erstmal im in moment bitte mal ab",
  true,
  FILLER
)
add(
  "auf mit das die der den dem ein eine einen modell modelle modellen noch mehr auch gar",
  true,
  FILLER
)
add("benutzen nutzen verwenden nehmen erlaubt ist sind", true, FILLER)
add(
  "currently now for please on with the a an any model models use using allowed is are at to",
  true,
  FILLER
)

---@type table<string, "and"|"or">
local CONJUNCTIONS = {}
add("und and sowie & +", "and", CONJUNCTIONS)
add("oder or / nor", "or", CONJUNCTIONS)

---Words that end a part, as a comma does.
---@type table<string, true>
local BREAKS = { aber = true, but = true, sondern = true, ["-"] = true }

-- The characters outside ASCII that matter here, as bytes: written out, a tool can neither lose nor change them.
local SMALL = { ["\195\132"] = "\195\164", ["\195\150"] = "\195\182", ["\195\156"] = "\195\188" }
local COMPOSED = { a = "\195\164", o = "\195\182", u = "\195\188" }
local COMBINING_DIAERESIS = "\204\136"
---Quotes and brackets that only surround a word: a blank.
local BLANKS = {
  "\226\128\158", -- low double quote
  "\226\128\156", -- left double quote
  "\226\128\157", -- right double quote
  "\226\128\152", -- left single quote
  "\226\128\153", -- right single quote
  "\226\128\154", -- low single quote
  "\194\171", -- left guillemet
  "\194\187", -- right guillemet
  "\194\160", -- no-break space
}
---Characters outside ASCII that end a part.
local SEPARATORS = {
  "\194\183", -- middle dot
  "\226\128\147", -- en dash
  "\226\128\148", -- em dash
  "\226\128\162", -- bullet
}

---Lower case for ASCII and the German umlauts; an umlaut written as a letter and a combining mark becomes one.
---@param text string
---@return string
local function lower(text)
  text = text:lower():gsub("\195[\132\150\156]", SMALL)
  return (text:gsub("([aou])" .. COMBINING_DIAERESIS, COMPOSED))
end

---@class Lib.ModelRule.Token
---@field word string lower case
---@field from integer first byte in the text
---@field to integer last byte in the text

---The text as parts (what commas, line ends, dashes and "aber" separate), each a list of words with their place.
---@param text string
---@return Lib.ModelRule.Token[][]
local function parts_of(text)
  local parts, part = {}, {}
  local from ---@type integer|nil

  ---@param to integer
  local function end_word(to)
    if from then
      local word = lower(text:sub(from, to))
      if BREAKS[word] then
        parts[#parts + 1], part = part, {}
      else
        part[#part + 1] = { word = word, from = from, to = to }
      end
      from = nil
    end
  end

  ---@param list string[]
  ---@param i integer
  ---@return integer|nil  # the length of the entry that starts at `i`
  local function starts(list, i)
    for _, entry in ipairs(list) do
      if text:sub(i, i + #entry - 1) == entry then
        return #entry
      end
    end
  end

  local i = 1
  while i <= #text do
    local c = text:sub(i, i)
    local blank = c:find("[%s\"'%(%)%[%]:]") and 1 or starts(BLANKS, i)
    -- a dot inside "5.6" belongs to the word; every other dot ends the part
    local dot_inside = c == "." and text:sub(i - 1, i + 1):find("^%d%.%d$") ~= nil
    local separator = (c:find("[,;!%.]") and not dot_inside) and 1 or starts(SEPARATORS, i)
    if c == "\n" or separator then
      end_word(i - 1)
      parts[#parts + 1], part = part, {}
      i = i + (separator or 1)
    elseif blank then
      end_word(i - 1)
      i = i + blank
    elseif c:find("[/&%+%?]") then
      end_word(i - 1)
      part[#part + 1] = { word = c, from = i, to = i }
      i = i + 1
    else
      from = from or i
      i = i + 1
    end
  end
  end_word(#text)
  parts[#parts + 1] = part
  return parts
end

---The family of a model id, or nil when it is none this module knows ("claude-code" alone names no family: Claude Code
---then takes the model of its own settings). An alias is an id as well (`opus`, `claude-code:sonnet`).
---
---Ollama also passes requests on to its own cloud: a name with the tag `cloud` or one that ends in `-cloud`
---(`gpt-oss:120b-cloud`) is never `local`. A model of the cloud that was given another name does not show it: only
---Ollama knows, `remote_host` in its answer to `/api/tags` and `/api/show`. A caller asks there before it says `is_local`.
---@param id string|nil
---@param is_local boolean? the model runs on this machine: `local`, whatever it is called
---@return Lib.ModelRule.Family|nil
function M.family(id, is_local)
  local tag = type(id) == "string" and lower(id):match(":([^:/]-)%s*$") or ""
  local hosted = tag:find("^%s*cloud$") ~= nil or tag:find("%-cloud$") ~= nil
  if is_local and not hosted then
    return "local"
  end
  if type(id) ~= "string" then
    return nil
  end
  local words, seen = {}, {}
  for word in lower(id):gmatch("%w+") do
    words[#words + 1] = word
    seen[word] = true
  end
  local first = words[1]
  if not first then
    return nil
  end
  for _, name in ipairs(CLAUDE) do
    if first == name or (seen.claude and seen[name]) then
      return name
    end
  end
  if first == "gpt" or first == "chatgpt" or first == "openai" or first:find("^o%d+$") then
    return "gpt"
  end
  if seen.gemini then
    return "gemini"
  end
  if first == "local" and not hosted then
    return "local"
  end
  return nil
end

---The families a word of the text names.
---@param word string
---@return Lib.ModelRule.Family[]|nil families
---@return boolean versioned the word carries a version, which a rule does not look at
local function model_word(word)
  if MODELS[word] then
    return MODELS[word], false
  end
  if word:find("[%d%-]") then
    local stem = word:match("^(%a+)%-?[%d%.]+$")
    if stem and MODELS[stem] then
      return MODELS[stem], true
    end
    local family = M.family(word)
    if family then
      return { family }, true
    end
  end
  return nil, false
end

---@class Lib.ModelRule.Item
---@field kind "directive"|"model"|"join"|"filler"|"unknown"
---@field value any
---@field from integer
---@field to integer

---The words of a part with their meaning.
---@param part Lib.ModelRule.Token[]
---@param versions table<string, true>
---@return Lib.ModelRule.Item[]
local function items_of(part, versions)
  local items = {}
  local neither = false
  local i = 1
  while i <= #part do
    local token, following = part[i], part[i + 1]
    local word = token.word
    local item = { kind = "filler", from = token.from, to = token.to } ---@type Lib.ModelRule.Item
    local phrase = following and PHRASES[word .. " " .. following.word]
    local families, versioned = model_word(word)
    if phrase then
      item.kind, item.value, item.to = "directive", phrase, following.to
      i = i + 1
    elseif word == "noch" and neither then
      item.kind, item.value = "join", "or"
    elseif DIRECTIVES[word] then
      item.kind, item.value = "directive", DIRECTIVES[word]
      neither = neither or word == "weder"
    elseif CONJUNCTIONS[word] then
      item.kind, item.value = "join", CONJUNCTIONS[word]
    elseif families then
      -- "Claude Opus" is one model
      local narrower = families == CLAUDE and following and MODELS[following.word]
      if
        narrower
        and #narrower == 1
        and narrower[1] ~= "gpt"
        and narrower[1] ~= "gemini"
        and narrower[1] ~= "local"
      then
        families, item.to = narrower, following.to
        i = i + 1
      end
      local number = part[i + 1]
      if number and number.word:find("^%d[%d%.]*$") then
        versioned, item.to = true, number.to
        i = i + 1
      end
      item.kind, item.value = "model", families
      if versioned then
        for _, family in ipairs(families) do
          versions[family] = true
        end
      end
    elseif not FILLER[word] then
      item.kind, item.value = "unknown", word
    end
    items[#items + 1] = item
    i = i + 1
  end
  return items
end

---@param items Lib.ModelRule.Item[]
---@param kind string
---@return boolean
local function has(items, kind)
  for _, item in ipairs(items) do
    if item.kind == kind then
      return true
    end
  end
  return false
end

---@param into Lib.ModelRule.Item[]
---@param more Lib.ModelRule.Item[]
local function append(into, more)
  for _, item in ipairs(more) do
    into[#into + 1] = item
  end
end

---A part split where "und" joins two whole instructions ("kein Fable und bevorzugt Opus"), and only there: "kein Fable
---und Opus" stays one part.
---@param items Lib.ModelRule.Item[]
---@return Lib.ModelRule.Item[][]
local function clauses_of(items)
  local pieces, joins = { {} }, {}
  for _, item in ipairs(items) do
    if item.kind == "join" then
      joins[#pieces] = item
      pieces[#pieces + 1] = {}
    else
      append(pieces[#pieces], { item })
    end
  end
  local clauses, current = {}, pieces[1]
  for i = 2, #pieces do
    local whole = has(current, "directive") and has(current, "model")
    if whole and has(pieces[i], "directive") and has(pieces[i], "model") then
      clauses[#clauses + 1] = current
      current = pieces[i]
    else
      append(current, { joins[i - 1] })
      append(current, pieces[i])
    end
  end
  clauses[#clauses + 1] = current
  return clauses
end

---@class Lib.ModelRule.Clause
---@field directive "off"|"only"|"prefer"|nil
---@field strict boolean it wants something off or alone
---@field alone boolean it wants something alone, in words that may name what is not known here
---@field cloud boolean it speaks of the cloud as a whole
---@field families Lib.ModelRule.Family[] in the order of the text
---@field reason Lib.ModelRule.UnreadReason|nil why it is unread
---@field word string|nil the word that is not known
---@field from integer
---@field to integer

---@param items Lib.ModelRule.Item[]
---@return Lib.ModelRule.Clause|nil  # nil for a part without a word that counts
local function read_clause(items)
  local clause = { strict = false, alone = false, cloud = false, families = {}, from = 0, to = 0 } ---@type Lib.ModelRule.Clause
  local named, offs, models = {}, 0, 0
  local mixed, unlisted, joined_and, off_first = false, false, false, false
  local after_model, between = false, false -- an instruction with a model on both sides: "Fable aus Opus an"
  local previous ---@type string|nil the last item that is no filler
  for _, item in ipairs(items) do
    if item.kind ~= "filler" then
      clause.from = clause.from == 0 and item.from or clause.from
    end
    clause.to = math.max(clause.to, item.to)
    if item.kind == "unknown" then
      clause.reason, clause.word = clause.reason or "word", clause.word or item.value
    elseif item.kind == "directive" then
      mixed = mixed or (clause.directive ~= nil and clause.directive ~= item.value)
      offs = offs + (item.value == "off" and 1 or 0)
      off_first = off_first or (item.value == "off" and #clause.families == 0)
      after_model = after_model or #clause.families > 0
      clause.strict = clause.strict or item.value ~= "prefer"
      clause.alone = clause.alone or item.value == "only"
      clause.directive = clause.directive or item.value
    elseif item.kind == "join" then
      joined_and = joined_and or item.value == "and"
    elseif item.kind == "model" then
      unlisted = unlisted or previous == "model"
      between = between or after_model
      models = models + 1
      clause.cloud = clause.cloud or item.value == CLOUD
      for _, family in ipairs(item.value) do
        if not named[family] then
          named[family] = true
          clause.families[#clause.families + 1] = family
        end
      end
    end
    if item.kind ~= "filler" then
      previous = item.kind
    end
  end
  if not previous then
    return nil
  end
  if not clause.reason then
    if mixed or offs > 1 then
      clause.reason = "two_directives"
    elseif #clause.families == 0 then
      clause.reason = "no_model"
    elseif not clause.directive then
      clause.reason = "no_directive"
    elseif
      unlisted
      or between
      or previous == "join"
      or (clause.directive == "off" and off_first and joined_and)
    then
      -- "kein Fable und Opus": is Opus off as well, or wanted?
      clause.reason = "unclear"
    elseif clause.cloud and clause.directive ~= "off" then
      if clause.directive == "only" and models == 1 then
        -- "only the cloud" says nothing about which model there, but it does say: none of this machine
        clause.directive, clause.families = "off", { "local" }
      else
        clause.reason = "unclear"
      end
    end
  end
  -- "avoid the cloud", "Cloud?": no instruction that is known here, and too much to pass over
  clause.strict = clause.strict or (clause.cloud and clause.directive == nil)
  return clause
end

---@param set table<string, true>
---@return Lib.ModelRule.Family[]
local function in_order(set)
  local out = {}
  for _, family in ipairs(M.FAMILIES) do
    if set[family] then
      out[#out + 1] = family
    end
  end
  return out
end

---The rule a text states. An empty text, or one that says nothing about models, is a rule that limits nothing.
---@param text string|nil
---@return Lib.ModelRule.Rule
function M.parse(text)
  text = type(text) == "string" and text or ""
  local off, only, ask, versions, preferred = {}, {}, {}, {}, {}
  local has_only = false
  local rule =
    { text = text, off = {}, prefer = {}, ask = {}, unread = {}, conflicts = {}, versions = {} } ---@type Lib.ModelRule.Rule
  local last ---@type Lib.ModelRule.Clause|nil the clause before, when it was read
  for _, part in ipairs(parts_of(text)) do
    for _, items in ipairs(clauses_of(items_of(part, versions))) do
      local clause = read_clause(items)
      if clause then
        -- "nur Opus, Sonnet": the list goes on. After an "off" it could be either, so it stays unread there.
        if
          clause.reason == "no_directive"
          and not clause.cloud
          and last
          and last.directive ~= "off"
        then
          clause.directive, clause.reason = last.directive, nil
        end
        if clause.reason then
          rule.unread[#rule.unread + 1] =
            { text = text:sub(clause.from, clause.to), reason = clause.reason, word = clause.word }
          if clause.strict then
            for _, family in ipairs(clause.families) do
              ask[family] = true
            end
          end
          if clause.alone then
            -- "only ..." with a word that is not known: whatever it names, every model of the cloud may be meant
            for _, family in ipairs(CLOUD) do
              ask[family] = true
            end
          end
        else
          for _, family in ipairs(clause.families) do
            if clause.directive == "off" then
              off[family] = true
            elseif clause.directive == "only" then
              only[family], has_only = true, true
            elseif not preferred[family] then
              preferred[family] = true
              rule.prefer[#rule.prefer + 1] = family
            end
          end
        end
        last = not clause.reason and clause or nil
      end
    end
  end
  rule.off, rule.ask, rule.versions = in_order(off), in_order(ask), in_order(versions)
  if has_only then
    rule.only = in_order(only)
  end
  local conflicts = {}
  for _, family in ipairs(M.FAMILIES) do
    local wanted = only[family] or preferred[family]
    if
      (off[family] and wanted)
      or (has_only and preferred[family] and not only[family] and family ~= "local")
    then
      conflicts[family] = true
    end
  end
  rule.conflicts = in_order(conflicts)
  return rule
end

---A rule for a text that is there but cannot be read: everything that is not local is asked about.
---@param text string|nil
---@return Lib.ModelRule.Rule
function M.unreadable(text)
  local rule = M.parse("")
  rule.text = text or ""
  rule.unreadable = true
  return rule
end

---Whether the rule says anything at all, understood or not.
---@param rule Lib.ModelRule.Rule|nil
---@return boolean
function M.is_active(rule)
  return rule ~= nil
    and (
      rule.unreadable == true
      or rule.only ~= nil
      or #rule.off > 0
      or #rule.prefer > 0
      or #rule.ask > 0
      or #rule.unread > 0
    )
end

---@param list string[]|nil
---@param value string|nil
---@return boolean
local function contains(list, value)
  for _, entry in ipairs(list or {}) do
    if entry == value then
      return true
    end
  end
  return false
end

---Whether a list of a rule speaks about a family; for one nobody knows: about the whole cloud.
---@param list string[]|nil
---@param family Lib.ModelRule.Family|nil
---@return boolean
local function covers(list, family)
  if family then
    return contains(list, family)
  end
  for _, name in ipairs(CLOUD) do
    if not contains(list, name) then
      return false
    end
  end
  return true
end

---What the rule says about a family: `ok`, `off` (not started by a program, and a person confirms it for one run) or
---`ask` (not started without asking). `only` speaks about models in the cloud: a local one is off only when named.
---A family nobody knows (nil) is a model of the cloud: off under `only`, and off (or asked about) when every family of
---the cloud is ("no cloud").
---@param rule Lib.ModelRule.Rule|nil
---@param family Lib.ModelRule.Family|nil
---@return "ok"|"off"|"ask" verdict
---@return Lib.ModelRule.Why|nil why
function M.decide(rule, family)
  if not rule then
    return "ok", nil
  end
  if covers(rule.off, family) then
    return "off", "off"
  end
  if rule.only and family ~= "local" and not contains(rule.only, family) then
    return "off", "only"
  end
  if rule.unreadable and family ~= "local" then
    return "ask", "unreadable"
  end
  if covers(rule.ask, family) then
    return "ask", "unread"
  end
  return "ok", nil
end

---The model a program takes when nobody chose one for this run. In this order: the recommendation of the task, what
---the rule prefers, the default, then the first family that is left. Without a rule only recommendation and default
---count, as if this module were not there.
---
---Gives back the default as it was handed in (a model id) or a family (`source` says which); nil when nothing is left.
---
---`can` holds for every answer, the default included and with no rule as well. A default of a family nobody knows is a
---model of the cloud: it stays only when `can` has a family of the cloud.
---
---A preference moves a local default to the cloud ("prefer Opus" with a local default is `opus`), and so does a
---default that is off. A caller whose text may not leave this machine says so in `can`: only `{ "local" }`, or no
---family of the cloud. The rule itself knows nothing about privacy.
---@param rule Lib.ModelRule.Rule|nil
---@param opts Lib.ModelRule.ChooseOpts
---@return string|nil model
---@return "recommended"|"prefer"|"default"|"left"|"nothing_left"|"none" source
function M.choose(rule, opts)
  ---@param family Lib.ModelRule.Family|nil
  ---@return boolean
  local function usable(family)
    return family ~= nil
      and (opts.can == nil or contains(opts.can, family))
      and M.decide(rule, family) == "ok"
  end

  if usable(opts.recommended) then
    return opts.recommended, "recommended"
  end
  local family = M.family(opts.default, opts.default_local)
  local default_can = opts.can == nil or contains(opts.can, family)
  if opts.default and not default_can and family == nil then
    for _, name in ipairs(CLOUD) do
      default_can = default_can or contains(opts.can, name)
    end
  end
  if not rule or not M.is_active(rule) then
    if not opts.default then
      return nil, "none"
    end
    if default_can then
      return opts.default, "default"
    end
    return nil, "nothing_left"
  end
  for _, preferred in ipairs(rule.prefer) do
    if usable(preferred) then
      return preferred, "prefer"
    end
  end
  if
    opts.default
    and default_can
    and (family ~= nil or opts.default_named)
    and M.decide(rule, family) == "ok"
  then
    return opts.default, "default"
  end
  for _, list in ipairs({ rule.only or {}, FALLBACK, M.FAMILIES }) do
    for _, candidate in ipairs(list) do
      -- a local model is never the answer to "the cloud model is off": it is another kind of answer
      if (candidate ~= "local" or contains(rule.only, "local")) and usable(candidate) then
        return candidate, "left"
      end
    end
  end
  return nil, "nothing_left"
end

---The rule in one line of English for a terminal or an agent: "off: fable; prefer: opus; not understood: ...".
---@param rule Lib.ModelRule.Rule|nil
---@return string  # "" for a rule that says nothing
function M.describe(rule)
  if not rule or not M.is_active(rule) then
    return ""
  end
  if rule.unreadable then
    return "the rule cannot be read: every model in the cloud is asked about"
  end
  local out = {}
  ---@param label string
  ---@param list string[]|nil
  local function say(label, list)
    if list and #list > 0 then
      out[#out + 1] = label .. ": " .. table.concat(list, ", ")
    end
  end
  say("off", rule.off)
  say("only", rule.only)
  say("prefer", rule.prefer)
  say("ask first", rule.ask)
  say("contradiction", rule.conflicts)
  local unread = {}
  for _, entry in ipairs(rule.unread) do
    unread[#unread + 1] = '"' .. entry.text .. '"'
  end
  say("not understood", unread)
  return table.concat(out, "; ")
end

---@type Lib.ModelRule
return M
