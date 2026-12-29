---@module 'lib.nvim.anonymize.contact'
--- The ways to reach someone: phone numbers, working hours with their time zone, e-mail addresses and the
--- hosts of their domains. Each pass hands back the text with a placeholder where the value stood.

local M = {}

local PHONE_MIN_DIGITS, PHONE_MAX_DIGITS = 7, 15

---Tell `sink` what was replaced: a function gets the two words, a list gets a `{ placeholder, value }` entry.
---@param sink Lib.Anonymize.Sink|nil
---@param placeholder string
---@param value string|nil
local function record(sink, placeholder, value)
  if not sink or not value or value == "" then
    return
  end
  if type(sink) == "function" then
    sink(placeholder, value)
  else
    sink[#sink + 1] = { placeholder = placeholder, value = value }
  end
end

---@param text string
---@return string[] lines
local function lines_of(text)
  return vim.split((text or ""):gsub("\r", ""), "\n", { plain = true })
end

local TIME_ZONES = {
  IST = true,
  CET = true,
  CEST = true,
  UTC = true,
  GMT = true,
  BST = true,
  EET = true,
  EEST = true,
  PST = true,
  PDT = true,
  EST = true,
  EDT = true,
  CST = true,
  CDT = true,
  MST = true,
  MDT = true,
  JST = true,
  SGT = true,
  HKT = true,
  AEST = true,
  AEDT = true,
}

---@param s string
---@return boolean
local function is_phone_sized(s)
  local digits = select(2, s:gsub("%d", ""))
  -- A date ("2026-09-30") has the digit count of a phone number and none of
  -- its meaning.
  return digits >= PHONE_MIN_DIGITS
    and digits <= PHONE_MAX_DIGITS
    and not s:find("%d%d%d%d%-%d%d%-%d%d")
end

--- Phone numbers, in the only three shapes that cannot be mistaken for
--- something else in a support case: a `+` prefix, a `00` prefix, or a
--- digit run directly after a label word (`labels`).
--- A bare 7-digit run is an id as often as a number, so it stays.
---@param text string
---@param sink? Lib.Anonymize.Sink
---@param labels? string[]  words a bare digit run directly follows ("Phone", "Tel")
---@return string redacted
---@return integer count
function M.phones(text, sink, labels)
  local count = 0
  ---@param s string
  ---@return string|nil
  local function hit(s)
    if not is_phone_sized(s) then
      return nil
    end
    count = count + 1
    record(sink, "[Telefon]", s)
    return "[Telefon]"
  end

  text = text:gsub("%+%d[%d \t%-%(%)%.]*%d", hit)
  -- `%f[%w]` rather than `%f[%d]`: the zeros of "INV0000123" are not a prefix.
  text = text:gsub("%f[%w]00%d[%d \t%-%(%)%.]*%d%f[%W]", hit)

  labels = labels or {}
  local out = {}
  for _, line in ipairs(lines_of(text)) do
    for _, label in ipairs(labels) do
      local needle = type(label) == "string" and label:lower() or ""
      local init = 1
      -- Lowered once per label and again only after a replacement changes the
      -- line, not on every search step: a long line with many hits would
      -- otherwise be lowered once per hit. `lower()` only touches ASCII bytes,
      -- so offsets stay valid in `line`.
      local lowered = needle ~= "" and line:lower() or ""
      while needle ~= "" do
        local s, e = lowered:find(needle, init, true)
        if not s then
          break
        end
        local at_word_start = s == 1 or not line:sub(s - 1, s - 1):match("[%w\128-\255]")
        local _, num_end, num_start = line:find("^[ \t:=%-%.]*()%+?%(?%d[%d \t%-%(%)%./]*%d", e + 1)
        if at_word_start and num_end and is_phone_sized(line:sub(num_start, num_end)) then
          record(sink, "[Telefon]", line:sub(num_start, num_end))
          line = line:sub(1, num_start - 1) .. "[Telefon]" .. line:sub(num_end + 1)
          lowered = line:lower()
          count = count + 1
          init = num_start + #"[Telefon]"
        else
          init = e + 1
        end
      end
    end
    out[#out + 1] = line
  end
  return table.concat(out, "\n"), count
end

--- End index of a clock time starting exactly at `pos` — `10:00`, `10:00 A.m`,
--- `9am`, `5 PM` — or nil. `hh:mm:ss` is rejected: that is a log timestamp,
--- not a working-hours bound.
---@param line string
---@param pos integer
---@return integer|nil
local function clock_at(line, pos)
  local _, e = line:find("^%d%d?:%d%d", pos)
  if e then
    if line:find("^:%d", e + 1) then
      return nil
    end
    local _, e_ampm = line:find("^%s*[aApP]%.?[mM]%.?", e + 1)
    return e_ampm or e
  end
  local _, e_ampm = line:find("^%d%d?%s*[aApP]%.?[mM]%.?", pos)
  return e_ampm
end

--- End index of the dash or `to` between two times, or nil.
---@param line string
---@param pos integer
---@return integer|nil
local function range_separator(line, pos)
  local _, e = line:find("^%s*%-+%s*", pos)
  if not e then
    _, e = line:find("^%s*\226\128[\147\148]%s*", pos)
  end -- en/em dash
  if not e then
    _, e = line:find("^%s+to%s+", pos)
  end
  return e
end

--- A working-hours range ("10:00 A.m-19:00 P.M [IST]", "9am - 5pm CET") plus
--- its trailing zone, replaced as one unit. Combined with a country or a
--- company it can re-identify a person even when the name is gone
--- (EXTRACTION.md §4.9).
---@param text string
---@param sink? Lib.Anonymize.Sink  `record`
---@return string redacted
---@return integer count
function M.hours(text, sink)
  local count = 0
  local out = {}
  for _, line in ipairs(lines_of(text)) do
    local pieces, pos, from = {}, 1, 1
    while pos <= #line do
      local s = line:find("%f[%d]%d", pos)
      if not s then
        break
      end
      local e1 = clock_at(line, s)
      local sep_end = e1 and range_separator(line, e1 + 1)
      local e2 = sep_end and clock_at(line, sep_end + 1)
      if e2 then
        local _, e_zone = line:find("^%s*[%[%(]%u%u%u?%u?[%]%)]", e2 + 1)
        if not e_zone then
          local _, e_word, word = line:find("^%s+(%u%u%u%u?)%f[%W]", e2 + 1)
          if word and TIME_ZONES[word] then
            e_zone = e_word
          end
        end
        pieces[#pieces + 1] = line:sub(from, s - 1) .. "[Arbeitszeit]"
        record(sink, "[Arbeitszeit]", line:sub(s, e_zone or e2))
        from = (e_zone or e2) + 1
        pos = from
        count = count + 1
      else
        pos = s + 1
      end
    end
    pieces[#pieces + 1] = line:sub(from)
    out[#out + 1] = table.concat(pieces)
  end
  return table.concat(out, "\n"), count
end

--- Bytes an e-mail local part may hold.
---@type table<integer, boolean>
local LOCAL_PART_BYTE = {}
for b = 0, 255 do
  LOCAL_PART_BYTE[b] = string.char(b):find("^[%w%.%%%+%-_'!#%$&%*/=%?%^`{|}~]$") ~= nil
end

--- E-mail addresses, replaced by `[E-Mail]`. A scan anchored on each `@`, not one
--- `gsub` with the greedy local-part class in front: that form tries every start
--- position of a long run of local-part bytes (a base64 blob, a token, a long
--- URL) and backtracks over the rest of the run each time, so a single 20 kB token
--- without an `@` took over a second. Here the local part is the run of class
--- bytes left of the `@` (never past the end of the last match, as `gsub` does
--- not reuse consumed bytes either) and the domain is matched once, anchored:
--- the same matches in linear time.
---@param text string
---@return string redacted
---@return integer count
---@return string[] domains  of the addresses, lower case, each once
---@return string[] addresses  as written, each once
function M.emails(text)
  local parts, count, copied, pos = {}, 0, 1, 1
  local domains, seen, addresses, seen_address = {}, {}, {}, {}
  while true do
    local at = text:find("@", pos, true)
    if not at then
      break
    end
    local from = at
    while from > copied and LOCAL_PART_BYTE[text:byte(from - 1)] do
      from = from - 1
    end
    local domain_end
    if from < at then
      domain_end = select(2, text:find("^[%w%.%-]+%.%a%a+", at + 1))
    end
    if domain_end then
      parts[#parts + 1] = text:sub(copied, from - 1)
      parts[#parts + 1] = "[E-Mail]"
      count = count + 1
      local domain = text:sub(at + 1, domain_end):lower()
      if not seen[domain] then
        seen[domain] = true
        domains[#domains + 1] = domain
      end
      local address = text:sub(from, domain_end)
      -- a query value or a URL's user part ("?pwd=x@y.example") is replaced as
      -- well, but it is no address to list (and may be a secret)
      if not seen_address[address] and not text:sub(from, at - 1):find("[=?&:/]") then
        seen_address[address] = true
        addresses[#addresses + 1] = address
      end
      copied, pos = domain_end + 1, domain_end + 1
    else
      pos = at + 1
    end
  end
  if count == 0 then
    return text, 0, domains, addresses
  end
  parts[#parts + 1] = text:sub(copied)
  return table.concat(parts), count, domains, addresses
end

-- Mail providers: their domain in an address names nobody.
local MAIL_PROVIDERS = {
  ["gmail.com"] = true,
  ["googlemail.com"] = true,
  ["outlook.com"] = true,
  ["hotmail.com"] = true,
  ["live.com"] = true,
  ["yahoo.com"] = true,
  ["gmx.de"] = true,
  ["gmx.at"] = true,
  ["gmx.net"] = true,
  ["web.de"] = true,
  ["icloud.com"] = true,
  -- the placeholder of a documentation example ("username@domain.com")
  ["domain.com"] = true,
  ["example.com"] = true,
}

--- Every host that is, or ends in, the domain of one of the text's e-mail
--- addresses ("App.acme.example", "`db.acme.example`", "@acme.example"),
--- replaced by `[Host]`: the customer's domain names the customer outside a URL
--- too. A domain on `keep_hosts` (or below one) and the mail providers stay.
--- Any letter case. One pass over the runs of host bytes, each looked up by its
--- suffixes (a search of the whole text per domain was quadratic on a text
--- with many addresses).
---@param text string
---@param domains string[]
---@param sink? Lib.Anonymize.Sink  `record`
---@return string redacted
---@return integer count
function M.domains(text, domains, sink, keep_hosts)
  local wanted, longest = {}, 0
  for _, domain in ipairs(domains) do
    local kept = MAIL_PROVIDERS[domain]
    for _, keep in ipairs(keep_hosts or {}) do
      kept = kept or domain == keep or domain:sub(-#keep - 1) == "." .. keep
    end
    if not kept then
      wanted[domain] = true
      longest = math.max(longest, #domain)
    end
  end
  if longest == 0 then
    return text, 0
  end
  local count = 0
  text = text:gsub("[%w%-%.]+", function(run)
    -- the dots of a sentence around the host stay ("see acme.example.")
    local lead = #run:match("^%.*")
    local e = #run
    while e > lead and run:byte(e) == 46 do
      e = e - 1
    end
    local host = run:sub(lead + 1, e):lower()
    if host == "" then
      return nil
    end
    -- the host is the domain, or ends in "." .. domain
    local hit = wanted[host]
    if not hit then
      local tail = host:sub(math.max(1, #host - longest))
      for pos in tail:gmatch("()%.") do
        if wanted[tail:sub(pos + 1)] then
          hit = true
          break
        end
      end
    end
    if not hit then
      return nil
    end
    count = count + 1
    record(sink, "[Host]", run:sub(lead + 1, e))
    return run:sub(1, lead) .. "[Host]" .. run:sub(e + 1)
  end)
  return text, count
end

return M
