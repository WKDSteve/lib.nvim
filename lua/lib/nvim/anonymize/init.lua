---@module 'lib.nvim.anonymize'
--- Replace what identifies someone by a `[...]` placeholder: secrets, e-mail addresses and their domains, phone
--- numbers, profile paths, hosts, IP and MAC addresses, and the exact strings a caller names. It finds shapes, not
--- names: a person or a company in running text stays unless it is one of `opts.known`. So it is a help for the
--- one who reads the result, not a promise about it.
---
--- The passes are in the submodules (`contact`, `locations`, `secrets`, `known`, `placeholders`), for a caller
--- with its own order.

local contact = require("lib.nvim.anonymize.contact")
local known = require("lib.nvim.anonymize.known")
local locations = require("lib.nvim.anonymize.locations")
local secrets = require("lib.nvim.anonymize.secrets")

local M = {}

---@alias Lib.Anonymize.Sink { placeholder: string, value: string }[]|fun(placeholder: string, value: string)

---@class Lib.Anonymize.Opts
---@field known? { [1]: string, [2]: string }[]  `{ value, placeholder }` pairs, replaced in any letter case
---@field locations? boolean  profile paths, hosts, IP and MAC addresses (default true)
---@field keep_hosts? string[]  hosts that stay, beside `locations.KEEP_HOSTS`
---@field phone_labels? string[]  words a phone number without `+`/`00` follows (default `M.PHONE_LABELS`)

---@type string[]
M.PHONE_LABELS = { "Phone", "Tel", "Telephone", "Mobile", "Telefon", "Mobil", "Handy" }

--- `text` anonymized.
---@param text string
---@param opts? Lib.Anonymize.Opts
---@return string redacted
---@return table<string, integer> counts  by what was replaced, only what was found
function M.redact(text, opts)
  opts = opts or {}
  local counts = {}
  local function add(name, n)
    if n and n > 0 then
      counts[name] = (counts[name] or 0) + n
    end
  end
  local hosts = vim.list_extend(vim.list_extend({}, locations.KEEP_HOSTS), opts.keep_hosts or {})
  local n
  text = (text or ""):gsub("\r\n", "\n")

  -- what the caller names goes first: a later pass would cut such a value up
  text, n = known.replace_known(text, opts.known or {})
  add("known", n)
  -- the login of a URL before the e-mail pass, which would take "pass@host" for an address
  text, n = secrets.userinfo(text)
  add("secrets", n)
  local domains
  text, n, domains = contact.emails(text)
  add("emails", n)
  text, n = secrets.redact(text)
  add("secrets", n)
  if opts.locations ~= false then
    local found
    text, found = locations.redact(text, nil, { keep_hosts = hosts })
    for name, number in pairs(found) do
      add(name, number)
    end
  end
  text, n = contact.domains(text, domains, nil, hosts)
  add("hosts", n)
  text, n = contact.hours(text)
  add("hours", n)
  text, n = contact.phones(text, nil, opts.phone_labels or M.PHONE_LABELS)
  add("phones", n)
  return text, counts
end

return M
