-- TESTS/anonymize_spec.lua -- lib.nvim.anonymize: what identifies someone becomes a placeholder, the rest stays.
return function(H)
  local eq, ok = H.eq, H.ok
  local anonymize = require("lib.nvim.anonymize")
  local contact = require("lib.nvim.anonymize.contact")
  local locations = require("lib.nvim.anonymize.locations")
  local placeholders = require("lib.nvim.anonymize.placeholders")

  local text = table.concat({
    "Mail jane.doe@acme.example or call +49 89 1234567.",
    "Password: kQ7p&X2m9 on ftp://svc:Hunter2@files.acme.example/in",
    [[Log in C:\Users\jdoe\app.log, server 10.20.30.40, docs https://www.w3.org/TR/]],
    "Contact ACME Widgets about it.",
  }, "\r\n")

  local out, counts = anonymize.redact(text, { known = { { "Acme Widgets", "[Account]" } } })
  for _, gone in ipairs({
    "jane.doe",
    "1234567",
    "kQ7p",
    "Hunter2",
    "jdoe",
    "10.20.30.40",
    "ACME Widgets",
  }) do
    ok(not out:find(gone, 1, true), "gone: " .. gone .. " in " .. out)
  end
  for _, kept in ipairs({ "https://www.w3.org/TR/", "app.log", "about it." }) do
    ok(out:find(kept, 1, true), "kept: " .. kept .. " in " .. out)
  end
  eq(counts.emails, 1, "one address")
  eq(counts.known, 1, "the named company, in another letter case")
  eq(counts.ipv4, 1, "one address of a machine")
  ok(placeholders.count(out) >= 5, "the placeholders are counted: " .. out)

  eq((anonymize.redact("plain words, version 1.2.3.4 of it")), "plain words, version 1.2.3.4 of it")
  eq((anonymize.redact("server 10.20.30.40", { locations = false })), "server 10.20.30.40")
  ok(
    anonymize
      .redact("see https://wiki.acme.example/x", { keep_hosts = { "wiki.acme.example" } })
      :find("wiki.acme.example", 1, true),
    "a host of the caller's list stays"
  )

  -- a sink as a function is told what was replaced
  local told = {}
  contact.phones("Tel: 0891234567", function(placeholder, value)
    told[#told + 1] = placeholder .. "=" .. value
  end, { "Tel" })
  eq(table.concat(told, " "), "[Telefon]=0891234567")

  local _, found = locations.redact("host 192.168.1.9 and 192.168.1.10", {})
  eq(found.ipv4, 2)
  eq(
    vim.inspect(placeholders.spans("a [Account] b [User]", { "Account" })),
    vim.inspect({ { 2, 11 }, { 14, 20 } })
  )
end
