-- TESTS/yaml_fidelity_spec.lua -- lib.lua.yaml: decode followed by encode must
-- not change or drop data; what cannot be written back is refused.
return function(H)
  local eq, ok = H.eq, H.ok
  local yaml = require("lib.lua.yaml")
  local null = require("lib.lua.null")

  local function roundtrip(text, label)
    local data, err = yaml.simple_parse(text)
    ok(data ~= nil, label .. ": decodes (" .. tostring(err) .. ")")
    local out, encode_err = yaml.encode(data)
    eq(encode_err, nil, label .. ": encodes")
    eq(out, text, label)
    return data
  end

  local function refused(text, needle, label)
    local data, err = yaml.simple_parse(text)
    eq(data, nil, label .. ": refused")
    ok(tostring(err):find(needle, 1, true) ~= nil, label .. ": says why, got " .. tostring(err))
  end

  -- a colon without a blank after it does not make a map
  local list = roundtrip("- http://example.com\n- 12:30\n- a:b", "colon scalars")
  eq(list[1], "http://example.com", "URL list item stays a scalar")
  eq(list[2], "12:30", "time list item stays a scalar")
  eq(roundtrip("u: http://x.org/a:1", "URL value").u, "http://x.org/a:1", "URL value")

  -- keys without a value survive, in the spelling they had
  local nulls = roundtrip("a: 1\nb:\nc: null\nd: ~", "null keys")
  ok(null.is_null(nulls.b) and null.is_null(nulls.c) and null.is_null(nulls.d), "null sentinel")
  local items = roundtrip("- a\n-\n- ~", "null list items")
  eq(#items, 3, "a null list item keeps its place")

  -- number and quote spellings
  local nums = roundtrip("a: 1.10\nb: 00123\nc: 0x1A\nd: 0.1234567890123456", "number spellings")
  eq(nums.a, 1.1, "1.10 is still a number")
  eq(nums.c, 26, "0x1A is still a number")
  eq(roundtrip("a: nan\nb: inf", "nan/inf").a, "nan", "nan is a string")
  eq(roundtrip("a: 'it''s'", "single quotes").a, "it's", "doubled quote is one quote")
  eq(
    roundtrip('a: "x\\ty\\n\\u00e9 \\"q\\" \\\\"', "double quotes").a,
    'x\ty\n\195\169 "q" \\',
    "escapes are decoded"
  )
  roundtrip("a: 'yes'\nb: \"1\"\nc: 'plain'", "needless quotes are kept")
  roundtrip("'a: b': 1\n\"c\\td\": 2\n'e': 3", "quoted keys")
  eq(roundtrip("http://x: 1", "key with a colon")["http://x"], 1, "key with a colon")
  roundtrip("a: []\nb: {x: 1}\nc:\n  - [1, 2]\n  - {y: 2}", "flow values are written back as read")

  -- a changed value is written anew, not from the remembered spelling
  local changed = yaml.simple_parse("a: 1.10")
  changed.a = 2
  eq(yaml.encode(changed), "a: 2", "a changed value drops the old spelling")

  -- a list at the indent of its key
  local compact = yaml.simple_parse("ports:\n- 80\n- - 1\n")
  eq(compact, nil, "nested one-line sequence is refused")
  local ports = yaml.simple_parse('ports:\n- "80:80"\n- a: 1\nnext: x\n')
  eq(ports.ports[1], "80:80", "same-indent list: first item")
  eq(ports.ports[2].a, 1, "same-indent list: map item")
  eq(ports.next, "x", "same-indent list ends at the next key")

  -- comments are reported instead of silently dropped
  for label, text in pairs({
    full_line = "# head\na: 1",
    inline = "a: 1 # one",
    quoted = 'a: "x # no" # yes',
    list_item = "- a # b",
    only_comment = "# nothing else",
  }) do
    local data = yaml.simple_parse(text)
    ok(data ~= nil, label .. ": still readable")
    local out, err = yaml.encode(data)
    eq(out, nil, label .. ": not written back")
    ok(tostring(err):find("comments", 1, true) ~= nil, label .. ": names the comments")
    ok(yaml.encode(data, { drop_comments = true }) ~= nil, label .. ": drop_comments writes")
  end
  eq(yaml.simple_parse("a: 1 # one").a, 1, "an inline comment is not part of the value")
  eq(yaml.simple_parse('a: "x # no" # yes').a, "x # no", "a quoted # is content")
  eq(yaml.simple_parse('a: ["x # no"]').a, '["x # no"]', "a quoted # in flow is content")
  ok(null.is_null(yaml.simple_parse("a: # later").a), "a comment is not a value")

  -- an escaped quote does not end a string inside a flow collection
  eq(yaml.simple_parse("a: ['it''s # x']").a, "['it''s # x']", "doubled quote in flow")
  eq(yaml.simple_parse('a: ["x\\" # y"]').a, '["x\\" # y"]', "escaped quote in flow")
  eq(yaml.simple_parse("a: ['x\\'] # y").a, "['x\\']", "a backslash is literal in single quotes")

  -- refused instead of changed
  refused("- -\t# x", "nested sequences", "list marker left by a comment")
  refused("a: 1\na: 2", "duplicate key", "duplicate key")
  refused("a: &x 1", "anchors", "anchor")
  refused("a: *x", "anchors", "alias")
  refused("a: |\nb: 1", "block scalars", "block scalar")
  refused("a: 'open", "unterminated", "unterminated quote")
  refused("a: 'x' y", "unexpected text", "text after a quote")
  refused('a: "\\q"', "escape", "unknown escape")
  refused("a:\n\tb: 1", "tab", "tab indentation")
  refused("a:1", "expected 'key: value'", "no blank after the colon")
  refused("a: 1\n- b: 2", "list item among mapping keys", "list item in a map")
  refused("  a: 1\nb: 2", "bad indentation", "dedent below the first line")

  -- more than one document is refused and named as such
  refused("---\na: 1", "multiple documents", "leading document marker")
  refused("z: 1\n--- b: 2", "at line 2", "document marker in front of a key")
  refused("a: 1\n...", "multiple documents", "document end marker")
  eq(yaml.simple_parse("a: ---\nb:\n  ---x: 1").a, "---", "dashes as a value are content")

  -- anchors that hide in a flow collection or behind a tag: sorted keys would
  -- put the alias in front of its anchor
  refused("z: [&a 1]\na: [*a]", "anchors", "anchor in a flow list")
  refused("a: {k: *x}", "anchors", "alias as a flow value")
  refused('a: {"k":*x}', "anchors", "alias after a quoted flow key")
  refused("a: [1, &x 2]", "anchors", "anchor after a comma")
  refused("- !t &a x", "anchors", "anchor behind a tag")
  refused("a: !t [*x]", "anchors", "alias in a tagged flow list")
  roundtrip("a: [a && b, \"*.lua\", '&x', x*y, 2 * 3]", "& and * inside flow scalars")

  -- a tag in front of an anchor or alias does not hide it
  refused("z: [!t &x 1]\na: [!t *x]", "anchors", "anchor behind a tag in a flow list")
  refused("a: {k: !t *x}", "anchors", "alias behind a tag in a flow map")
  refused("a: [!t !u *x]", "anchors", "alias behind two tags")
  refused("!t &x k: 1", "anchors", "anchored key behind a tag")
  refused("- !t *x : 1", "anchors", "alias key behind a tag in a list")
  refused("? *x : 1", "anchors", "alias as a complex key")
  refused("z: {? &x k: 1}", "anchors", "anchored complex key in a flow map")
  refused("z: {[b]:*x}", "anchors", "alias after a collection as key")
  roundtrip("a: [b ? *c, !t x*y, d:&e]", "& and * inside plain flow scalars")

  -- the next lines of an open flow collection would be sorted as keys
  refused("z: {x: 1,\na: 2}", "several lines", "open flow map")
  refused("z: [x,\na: y]", "several lines", "open flow list")
  refused('z: ["x,\na: y"]', "several lines", "open quote in a flow list")
  refused("z: !t [x, # c\na: y]", "several lines", "open tagged flow list")
  refused("- [x,", "several lines", "open flow list in a list")
  roundtrip("y: 1\nz: {a: b 'c}", "a quote inside a plain flow scalar")
  roundtrip("a: {{ .Values.x }}\nb: [x] y [", "text behind a closed collection")

  -- a tag comes back where it was, also in front of a quoted key or a flow map
  local tagged = roundtrip('!t "k: #": 1', "tagged quoted key")
  eq(tagged['!t "k: #"'], 1, "the tag stays part of the key")
  eq(getmetatable(tagged).__yaml_comments, nil, "no comment inside the quoted key")
  eq(roundtrip('!t "c # d": 2\na: 1', "tagged key with a hash")['!t "c # d"'], 2, "its value")
  local flows = yaml.simple_parse('- !t {a: b}\n- !u "x: y"')
  eq(flows[1], "!t {a: b}", "a tagged flow map in a list is one value")
  eq(flows[2], '!u "x: y"', "a tagged quoted scalar in a list is one value")
  eq(yaml.encode(flows), '- !t {a: b}\n- !u "x: y"', "written back where they were")
  eq(yaml.encode(yaml.simple_parse("z: !reset []\na: !reset null")), "a: !reset null\nz: !reset []")

  -- a tag does not make a block scalar readable
  refused("a: !t |\n  # content\nb: 1", "block scalars", "tagged block scalar")
  refused("- !!str >-", "block scalars", "tagged folded scalar")

  -- a lone carriage return is a line break in YAML
  refused("# c\ra: 1", "carriage return", "CR behind a comment")
  refused("z: 1\ra: 2", "carriage return", "CR between keys")
  eq(yaml.encode(yaml.simple_parse("b: 1\r\na: 2\r\n")), "a: 2\nb: 1", "CRLF is read")

  -- a byte order mark stays in front, whatever the keys do
  local bom = "\239\187\191"
  local marked = yaml.simple_parse(bom .. "z: 1\na: 2")
  eq(marked.z, 1, "the mark is not part of the first key")
  eq(yaml.encode(marked), bom .. "a: 2\nz: 1", "the mark is written first")
  roundtrip(bom .. "- a", "mark in front of a list")
  roundtrip(bom, "nothing but a mark")
  eq(yaml.encode(yaml.simple_parse(bom .. "# c\na: 1"), { drop_comments = true }), bom .. "a: 1")
  refused(bom .. "---\na: 1", "multiple documents", "marker behind a mark")

  -- quotes stay where the bare word would be a list, map, tag or bool
  for _, q in ipairs({
    "'[1]'",
    '"{a: 1}"',
    "'{'",
    "'True'",
    '"NULL"',
    "'!x'",
    "'@x'",
    "'`x'",
    "'%x'",
    "'.inf'",
    "'0o17'",
    "'|x'",
    "'? x'",
    '"{{ x }}"',
    "', x'",
  }) do
    roundtrip("a: 1\nz: " .. q, "quoted value " .. q)
    roundtrip("- " .. q, "quoted item " .. q)
  end

  -- the blank between a tag and the colon is part of the tag's spelling
  roundtrip("!t : 1\na: 2", "tag as a key")
  roundtrip("? : x", "empty complex key")
  eq(yaml.encode(yaml.simple_parse('- !t : "["')), '-\n  !t : "["', "tag key in a list")

  -- `? ` in front of a quoted # does not make it a comment
  refused('- ? " #" x', "unexpected text", "text behind a quoted complex key")
  eq(getmetatable(yaml.simple_parse('- ? "a # b"')).__yaml_comments, nil, "quoted # behind ?")
  refused("- ? &a x", "anchors", "anchor behind ?")

  -- nothing may become the start of the document that was not there
  refused("- \239\187\191: x", "byte order mark", "mark in front of a list item key")
  refused("# c\n  " .. "\239\187\191a: 1", "byte order mark", "mark behind a comment")
  refused("a: 1\n\239\187\191b: 2", "byte order mark", "mark on a later line")
  refused("  --- a: 1", "multiple documents", "indented marker on the first line")
  refused("  a: 1\n  ... b: 2", "multiple documents", "indented marker on the top level")
  roundtrip("a:\n  --- b: 1", "dashes in a nested key")
  for _, key in ipairs({ "--- a", "... b", "---\tc" }) do
    local out = yaml.encode({ [key] = 1 })
    eq(yaml.simple_parse(out)[key], 1, "built key " .. vim.inspect(key))
  end

  -- a tag does not turn a quoted # into a comment
  eq(roundtrip('a: !!str "x # y"', "tagged quoted scalar").a, '!!str "x # y"', "tag keeps #")
  roundtrip("a: !t [\"x # y\"]\nb: !t 'it''s # z'", "tagged flow and single quoted")
  refused('a: !t "x" y', "unexpected text", "text after a tagged quoted scalar")

  -- the comment refusal names the line
  for text, line in pairs({
    ["a: 1\nb: 2 # x"] = 2,
    ["a: 1 # x\n# y"] = 1,
    ["a: 1\n\n# y\nb: 2 # x"] = 3,
    ['a: !t "v" # x'] = 1,
  }) do
    local data = yaml.simple_parse(text)
    eq(getmetatable(data).__yaml_comments, true, "the flag stays a plain true")
    local _, err = yaml.encode(data)
    ok(
      tostring(err):find("at line " .. line .. ")", 1, true) ~= nil,
      "comment line: " .. tostring(err)
    )
  end

  -- strings from elsewhere are quoted where the decoder would read them differently
  for _, s in ipairs({ "x # y", "a:\tb", "*.lua", "&a", "|", ">-", "\tx", "x\t" }) do
    local out = yaml.encode({ k = s })
    eq(yaml.simple_parse(out).k, s, "string " .. vim.inspect(s))
    eq(yaml.encode(yaml.simple_parse(out)), out, "stable " .. vim.inspect(s))
  end
  for _, key in ipairs({ "a: b", "#c", "'q", "x #y", "d:", " e" }) do
    local out = yaml.encode({ [key] = 1 })
    eq(yaml.simple_parse(out)[key], 1, "key " .. vim.inspect(key))
  end
  eq(yaml.encode({ k = "a\27b" }), nil, "a control character is not written raw")

  -- a string the caller built (say from JSON) is quoted where a YAML reader
  -- would take the bare word for a list, map, tag, bool, null or float
  local others =
    { "[1]", "{a: 1}", "]", "}", ", x", "!t", "%x", "@x", "`x", "|x", ">x", "? x", "?" }
  vim.list_extend(others, { "-\tx", "True", "FALSE", "Null", ".nan", "-.Inf", "+.INF", "0o17" })
  for _, s in ipairs(others) do
    local out = yaml.encode({ k = s })
    eq(out, "k: '" .. s .. "'", "built string is quoted: " .. vim.inspect(s))
    eq(yaml.simple_parse(out).k, s, "built string reads back: " .. vim.inspect(s))
    eq(yaml.encode(s), "'" .. s .. "'", "top-level string is quoted: " .. vim.inspect(s))
  end
  for _, key in ipairs({ "!a", "%b", "@c", "`d", "]e", "}f", ",g", "|", ">", "?", "? h", "-\ti" }) do
    local out = yaml.encode({ [key] = 1 })
    eq(out, "'" .. key .. "': 1", "indicator key is quoted: " .. vim.inspect(key))
  end

  -- a decoded document stays as it was read, also after its items moved
  local doc =
    roundtrip("- [1, 2]\n- !!str x\n- True\n- .inf", "flow, tag, bool and float spellings")
  doc[1], doc[2] = doc[2], doc[1]
  eq(yaml.encode(doc), "- !!str x\n- [1, 2]\n- True\n- .inf", "moved items are not quoted")
  doc[1] = "[3]"
  eq(yaml.encode(doc), "- [3]\n- [1, 2]\n- True\n- .inf", "a new flow text in a decoded document")
  -- a part of a decoded document keeps what was read, too
  local part = yaml.simple_parse("a:\n  b: [1]\n  !c: 2").a
  eq(yaml.encode(part), "!c: 2\nb: [1]", "subtree keeps its source spelling")
end
