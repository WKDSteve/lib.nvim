-- TESTS/strings_change_case_spec.lua — lib.lua.strings.case.change_case: words with non-ASCII letters

return function(H)
  local change_case = require("lib.lua.strings.case").change_case

  for _, c in ipairs({
    { "über größe", "title", "Über Größe" },
    { "ÜBER GRÖSSE", "title", "Über Grösse" },
    { "don't don’t h2o 2nd", "title", "Don't Don’t H2o 2Nd" }, -- `2nd` as before: a digit starts no word
    {
      "foo_bar—baz „zitat“ «été» 3×vier",
      "title",
      "Foo_Bar—Baz „Zitat“ «Été» 3×Vier",
    },
    { "мир ñandú", "title", "мир Ñandú" }, -- Cyrillic keeps its case
    { "Übel ÄRGER × ÷ ß", "lower", "übel ärger × ÷ ß" },
    { "übel ärger × ÷ ß ÿ", "upper", "ÜBEL ÄRGER × ÷ ß ÿ" },
    { "ÜBER Alles", "sentence", "Über alles" },
    { "  eingerückt", "sentence", "  Eingerückt" },
    { "bad \195 \164 bytes", "title", "Bad \195 \164 Bytes" },
    { "", "title", "" },
  }) do
    H.eq(change_case(c[1], c[2]), c[3], ("change_case(%q, %s)"):format(c[1], c[2]))
  end
end
