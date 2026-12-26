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
  roundtrip(bom .. "---\na: 1", "marker behind a mark")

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
  roundtrip('- !t : "["', "tag key in a list")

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

  -- a decoded document stays as it was read; moved items are refused, see below
  local doc =
    roundtrip("- [1, 2]\n- !!str x\n- True\n- .inf", "flow, tag, bool and float spellings")
  doc[1], doc[2] = doc[2], doc[1]
  eq(yaml.encode(doc), nil, "moved items are not guessed")
  -- under a key the new text is still the source text of a flow collection
  local keyed = yaml.simple_parse("a: 1")
  keyed.a = "[3]"
  eq(yaml.encode(keyed), "a: [3]", "a new flow text under a key of a decoded document")
  -- a new string that only looks like flow or tag text is quoted
  for _, text in ipairs({ "[a", "{a", "!t |", "!x &y", "!t 'x' y", "? [a" }) do
    local decoded = yaml.simple_parse("k: 1\nl:\n  - 2")
    decoded.k, decoded.l[1] = text, text
    local again, why = yaml.simple_parse(yaml.encode(decoded))
    ok(again ~= nil, text .. ": reads back (" .. tostring(why) .. ")")
    eq(again and again.k, text, text .. ": as a value")
    eq(again and again.l[1], text, text .. ": as a list item")
  end

  -- a part of a decoded document keeps what was read, too
  local part = yaml.simple_parse("a:\n  b: [1]\n  !c: 2").a
  eq(yaml.encode(part), "!c: 2\nb: [1]", "subtree keeps its source spelling")

  -- `- name: x` with lines at the column of `name` is one map
  local steps = roundtrip("- name: x\n  val: y\n- name: z\n  val: 2", "compact maps")
  eq(#steps, 2, "two items")
  eq(steps[1].name, "x", "first key")
  eq(steps[1].val, "y", "continuation key")
  eq(steps[2].val, 2, "second item")
  roundtrip("- a: 1", "single key stays compact")
  roundtrip("-\n  a: 1\n  b: 2", "a bare dash stays bare")
  roundtrip("- a: 1\n  b: 2\n-\n  c: 3\n  d: 4", "both forms side by side")
  roundtrip("jobs:\n  - id: a\n    run: b\n  - id: c\n    run: d\nz: 1", "under a key")
  local same = yaml.simple_parse("l:\n- a: 1\n  b: 2\nm: 3")
  eq(same.l[1].b, 2, "list at the indent of its key")
  eq(yaml.encode(same), "l:\n  - a: 1\n    b: 2\nm: 3", "written one level deeper")
  local wide = yaml.simple_parse("-   a: 1\n    b: 2")
  eq(wide[1].b, 2, "several blanks behind the dash")
  eq(yaml.encode(wide), "- a: 1\n  b: 2", "written with one blank")
  eq(yaml.encode(wide, { indent = 4 }), "-   a: 1\n    b: 2", "the column follows the indent")
  eq(yaml.encode(wide, { indent = 1 }), "-\n a: 1\n b: 2", "no room for the compact form")
  local deep = yaml.simple_parse("x:\n  - a: 1\n    b: 2")
  eq(
    yaml.simple_parse(yaml.encode(deep, { indent = 2.5 }) or "").x[1].b,
    2,
    "uneven indent reads back"
  )

  -- nested lists and maps inside such a map
  local nested =
    roundtrip("- a:\n    b: 1\n    c:\n      - d: 2\n        e: 3\n      - f\n  g:", "nested")
  eq(nested[1].a.c[1].e, 3, "deeply nested value")
  ok(null.is_null(nested[1].g), "key without a value in the item")
  local empty_first = roundtrip("- a:\n  b: 1", "first key without a value")
  ok(null.is_null(empty_first[1].a) and empty_first[1].b == 1, "it is a sibling, not a child")
  local under = yaml.simple_parse("- a:\n  - x\n  - y\n  b: 1")
  eq(under[1].a[2], "y", "list at the column of its key")
  eq(under[1].b, 1, "the map goes on behind it")
  eq(yaml.encode(under), "- a:\n    - x\n    - y\n  b: 1")

  -- values keep their spelling; keys are sorted, also off the dash line
  roundtrip("- a: 'x: y'\n  b: \"t\\tu\"\n  c: 1.10\n  d: ~\n  e: !t [1]\n  f: {g: 1}", "values")
  eq(
    yaml.encode.pretty(yaml.simple_parse("- z: 1\n  '# q': 2\n  !t a: 3\n  b:\n    - 4")),
    "- !t a: 3\n  '# q': 2\n  b:\n    - 4\n  z: 1",
    "sorted and still compact"
  )
  -- a key that would turn the dash line into a flow collection
  local flowish = yaml.simple_parse("- z: 1\n  !t [a: 2")
  local flow_out = yaml.encode(flowish)
  eq(flow_out, "-\n  !t [a: 2\n  z: 1", "falls back to the bare dash")
  eq(yaml.simple_parse(flow_out)[1].z, 1, "and reads back")

  -- changed documents
  local edit = yaml.simple_parse("- b: 1\n  c: 2")
  edit[1].a = { 3 }
  eq(yaml.encode(edit), "- a:\n    - 3\n  b: 1\n  c: 2", "a new key moves to the dash line")
  edit[1] = { n = 1, m = 2 }
  eq(yaml.encode(edit), "-\n  m: 2\n  n: 1", "a built map keeps the bare dash")
  local emptied = yaml.simple_parse("- b: 1")
  emptied[1].b = nil
  eq(yaml.encode(emptied), "-", "an emptied map")

  -- comments in between are still reported, at their line
  for text, line in pairs({
    ["- a: 1\n  # c\n  b: 2"] = 2,
    ["- a: 1\n# c\n  b: 2"] = 2,
    ["- a: 1 # c\n  b: 2"] = 1,
    ["- a: 1\n  b: 2 # c"] = 2,
  }) do
    local data = yaml.simple_parse(text)
    eq(data[1].b, 2, "comment does not end the map")
    local out, err = yaml.encode(data)
    eq(out, nil, "not written back")
    ok(tostring(err):find("at line " .. line .. ")", 1, true) ~= nil, tostring(err))
    eq(yaml.encode(data, { drop_comments = true }), "- a: 1\n  b: 2", "drop_comments")
  end

  eq(yaml.encode(yaml.simple_parse("- a: 1\r\n  b: 2\r\n")), "- a: 1\n  b: 2", "CRLF")

  refused("- a: 1\n b: 2", "bad indentation at line 2", "between dash and key")
  refused("- a: 1\n   b: 2", "bad indentation at line 2", "behind the key column")
  refused("- a: 1\n  b: 2\n   c: 3", "bad indentation at line 3", "later line too deep")
  refused("- a: x\n  y", "expected 'key: value'", "text continuation")
  refused("- a\n  b: 1", "bad indentation", "a scalar item has no further keys")
  refused("- a: 1\n  - b", "list item among mapping keys", "list item as a further key")
  refused("- a: 1\n  a: 2", "duplicate key 'a' at line 2", "duplicate key")
  refused("- a: 1\n  b: &x 2", "anchors", "anchor in a further line")
  refused("- a: 1\n  b: *x", "anchors", "alias in a further line")
  refused("- a: 1\n  <<: *x", "anchors", "merge key")
  refused("- a: |\n    t", "block scalars", "block scalar on the dash line")
  refused("- a: 1\n  b: >-\n    t", "block scalars", "block scalar further down")
  refused("- a: 1\n\tb: 2", "tab", "tab as indentation")
  refused("- a: 1\n  \tb: 2", "tab", "tab behind blanks")
  refused("- \ta: 1\n  b: 2", "tab behind '-'", "tab behind the dash")
  refused("-  \ta:\n     b: 2", "tab behind '-'", "tab behind the dash, nested")
  refused("- a: 1\n  b: [1,\n  c: 2]", "several lines", "open flow further down")
  refused("- ? a: 1\n  b: 2", "'? ' keys", "complex key on the dash line")
  refused("- a: 1\n  ? b: 2", "'? ' keys", "complex key further down")
  refused("- !t ? a:\n    b: 2", "'? ' keys", "tagged complex key with a child")
  eq(yaml.simple_parse("- \ta: 1")[1].a, 1, "a tab behind a lone one-key item")
  roundtrip("- ? a: 1", "a lone complex key line")

  -- one `---` in front of the content is kept
  local started = roundtrip("---\nb: 1", "document start")
  eq(started.b, 1, "content behind it")
  eq(yaml.encode(yaml.simple_parse("---\nz: 1\na: 2")), "---\na: 2\nz: 1", "stays first")
  roundtrip(bom .. "---\n- a: 1\n  b: 2", "mark, start and a compact list")
  roundtrip("---", "nothing but a start")
  roundtrip(bom .. "---", "mark and start")
  eq(yaml.encode(yaml.simple_parse("---  \t\r\na: 1\r\n")), "---\na: 1", "blanks and CRLF")
  local headed = yaml.simple_parse("# head\n\n---\na: 1")
  eq(yaml.encode(headed), nil, "a comment in front is still reported")
  eq(yaml.encode(headed, { drop_comments = true }), "---\na: 1")

  refused("--- a: 1", "multiple documents", "content behind the marker")
  refused("--- # c\na: 1", "multiple documents", "comment behind the marker")
  refused("--- !t\na: 1", "multiple documents", "tag behind the marker")
  refused("---\n---\na: 1", "at line 2", "second marker")
  refused("---\na: 1\n---", "at line 3", "trailing marker")
  refused("---\na: 1\n---\nb: 2", "at line 3", "second document")
  refused("a: 1\n---", "at line 2", "marker behind content")
  refused("...\na: 1", "multiple documents", "end marker in front")
  refused("---\na: 1\n...", "multiple documents", "end marker behind")
  refused("%YAML 1.2\n---\na: 1", "at line", "directive")
  refused("%TAG ! tag:x,2000:\n---\na: 1", "at line", "tag directive")
  refused("  ---\na: 1", "expected 'key: value'", "indented marker line")

  -- spellings of list items belong to positions: a list that changed since it
  -- was read is written without them
  local function parsed(text)
    return assert(yaml.simple_parse(text))
  end
  local function ambiguous(data, label)
    local out, err = yaml.encode(data)
    eq(out, nil, label .. ": refused")
    ok(
      tostring(err):find("changed since it was read", 1, true) ~= nil,
      label .. ": " .. tostring(err)
    )
  end
  for label, text in pairs({
    quoted_first = "- '[1]'\n- [1]\n- x",
    bare_first = "- [1]\n- '[1]'\n- x",
    map_value = "a:\n  - '{a: 1}'\n  - {a: 1}",
    tag = "- x\n- !t y",
    word = "- x\n- 'True'",
  }) do
    local data = parsed(text)
    eq(yaml.encode(data), text, label .. ": unchanged")
    local items_of = data.a or data
    table.remove(items_of, 1)
    ambiguous(data, label .. ": removed")
  end
  local moved = parsed("- '[1]'\n- x")
  moved[1], moved[2] = moved[2], moved[1]
  ambiguous(moved, "moved")
  local added = parsed("- a")
  added[2] = "[1]"
  ambiguous(added, "added to a plain list")
  local edited = parsed("- [1]\n- a")
  edited[2] = "b"
  ambiguous(edited, "another item changed")
  local holed = parsed("- '[1]'\n- x\n- y")
  holed[2] = nil
  local function holed_at(data, needle, label)
    local out, err = yaml.encode(data)
    eq(out, nil, label .. ": refused")
    ok(tostring(err):find(needle, 1, true) ~= nil, label .. ": " .. tostring(err))
  end
  holed_at(holed, "list at the top level: item 2 is missing", "a list with a hole")
  ambiguous({ part = added }, "inside a table built in Lua")

  -- without an ambiguous string the whole list is written; numbers keep their spelling
  local plain = parsed("- 1.10\n- 'b'\n- c\n- ~\n- True")
  table.remove(plain, 5)
  eq(yaml.encode(plain), "- 1.10\n- b\n- c\n- null", "no spelling moves to another item")
  local typed = parsed("- '1'\n- 1")
  typed[1], typed[2] = typed[2], typed[1]
  eq(yaml.encode(typed), "- 1\n- '1'", "types stay with their values")
  -- text that cannot have been a bare item is quoted
  local broken = parsed("- '[a'\n- '- x'\n- 'k: v'\n- x")
  table.remove(broken)
  eq(yaml.encode(broken), "- '[a'\n- '- x'\n- 'k: v'", "only quoted text")

  -- YAML 1.1 words stay strings for every reader
  local words = parsed("- 'yes'\n- on\n- '12:30'\n- x")
  table.remove(words)
  eq(yaml.encode(words), "- 'yes'\n- on\n- '12:30'", "as quoted as they were")
  local both = parsed("- 'yes'\n- yes\n- x")
  table.remove(both)
  ambiguous(both, "a word written both ways")

  -- maps among the items do not matter, only that they still are maps
  local maps = parsed("- '[1]'\n- a: 1\n- b: 2")
  maps[2], maps[3] = maps[3], maps[2]
  eq(yaml.encode(maps), "- '[1]'\n- b: 2\n- a: 1", "moved maps")
  maps[2] = null.NULL
  ambiguous(maps, "a map replaced by null")

  -- a caller that moves the spellings along with the items keeps them
  local pruned = parsed("- 1.10\n- [1]\n- '[2]'\n- x")
  local meta = getmetatable(pruned)
  local copy, raw = {}, {}
  for k, v in pairs(meta) do
    copy[k] = v
  end
  for new, old in ipairs({ 1, 3 }) do
    raw[new] = meta.__yaml_raw[old]
  end
  copy.__yaml_raw = raw
  local smaller = setmetatable({ pruned[1], pruned[3] }, copy)
  eq(yaml.encode(smaller), "- 1.10\n- '[2]'", "moved spellings are used")
  smaller[3] = "[3]"
  ambiguous(smaller, "a new string next to moved spellings")

  -- a number keeps its type and digits in a changed list
  local function appended(text)
    local data = parsed(text)
    local list_of = data.v or data
    list_of[#list_of + 1] = "new"
    return data
  end
  eq(yaml.encode(appended("- 1.0\n- 2")), "- 1.0\n- 2\n- new", "a float stays a float")
  eq(yaml.encode(appended("v:\n- 1.0")), "v:\n  - 1.0\n  - new", "also below a key")
  eq(
    yaml.encode(appended("- 9007199254740993\n- -9007199254740993")),
    "- 9007199254740993\n- -9007199254740993\n- new",
    "a big integer keeps its digits"
  )
  local gone = parsed("- 1.0\n- x\n- y")
  gone.k = "z"
  eq(yaml.encode(gone), "1: 1.0\n2: x\n3: y\nk: z", "also in a list that became a map")
  ambiguous(appended("- 1\n- 1.0"), "one number as integer and float")
  ambiguous(appended("- 9007199254740992\n- 9007199254740993"), "one double, two integers")
  eq(yaml.encode(appended("- 26\n- 0x1A")), "- 26\n- 26\n- new", "same type, two spellings")
  local zero = parsed("- -0\n- x")
  zero[1] = 0
  eq(yaml.encode(zero), "- 0\n- x", "the sign of zero is the value's")

  -- digits with "_" are a number to YAML 1.1: a quoted one stays quoted
  eq(
    yaml.encode(appended("- '1_000.5'\n- '0x_1F'")),
    "- '1_000.5'\n- '0x_1F'\n- new",
    "underscore numbers"
  )

  -- moved spellings are only used while they read back as the value at their place
  local function carried(text, raws)
    local data = parsed(text)
    local meta_copy = {}
    for k, v in pairs(getmetatable(data)) do
      meta_copy[k] = v
    end
    meta_copy.__yaml_raw = raws
    return setmetatable(data, meta_copy)
  end
  eq(
    yaml.encode(carried("- 1\n- 2", {
      { value = 1, text = "[1]" },
      { value = 2, text = "'2'" },
    })),
    "- 1\n- 2",
    "a spelling of another type is dropped"
  )
  eq(
    yaml.encode(carried("- a\n- b", {
      { value = "a", text = "b" },
      { value = "b", text = "b # c\nd" },
    })),
    "- a\n- b",
    "a spelling of another value is dropped"
  )
  eq(
    yaml.encode(
      carried("- 1.5\n- 0", { { value = 1.5, text = "1.50" }, { value = 0, text = "-0" } })
    ),
    "- 1.50\n- 0",
    "the sign of zero is checked"
  )
  eq(yaml.encode(carried("- 'yes'\n- x", {})), "- 'yes'\n- x", "a lost quoted word stays quoted")
  eq(
    yaml.encode(carried("- yes\n- 'yes'", { [2] = { value = "yes", text = "'yes'" } })),
    "- yes\n- 'yes'",
    "a bare word next to a quoted one"
  )

  -- a list with a hole is refused with its place, not written as a map
  local below = parsed("a:\n  b:\n  - x\n  - y\n  - z")
  below.a.b[2] = nil
  holed_at(below, "list at a.b: item 2 is missing", "a decoded list below keys")
  local first_gone = parsed("l:\n- x\n- y\n- z")
  first_gone.l[1] = nil
  holed_at(first_gone, "list at l: item 1 is missing", "the first item of a decoded list")
  holed_at({ { v = { "a", nil, "c" } } }, "list at [1].v: item 2 is missing", "a built list")
  holed_at(
    { l = { nil, "b", "c" } },
    "list at l: item 1 is missing",
    "a built list without a start"
  )
  holed_at({ l = { [1] = "a", [9] = "b" } }, "item 2 is missing", "it starts like a list")
  local in_item = parsed("- a: 1\n  b:\n  - x\n  - y\n  - z")
  in_item[1].b[2] = nil
  holed_at(in_item, "list at [1].b: item 2 is missing", "a list in a map in a list")
  -- maps with number keys are maps
  local numbered = roundtrip("1: a\n3: c", "a decoded map with number keys")
  eq(numbered["3"], "c", "its keys are strings")
  numbered["9"] = "i"
  eq(yaml.encode(numbered), "1: a\n3: c\n9: i", "and stays a map")
  eq(yaml.encode({ [200] = "ok", [404] = "no" }), "200: ok\n404: no", "far-apart numbers are a map")
  eq(yaml.encode({ [2024] = 1 }), "2024: 1", "a single year is a map")
  eq(yaml.encode({ [1] = "a", [3] = "c", k = 1 }), "1: a\n3: c\nk: 1", "with a name it is a map")

  -- a string that was read quoted stays quoted where it is moved to
  for _, text in ipairs({ "[1]", "{a: 1}", "True", "!t x", "yes", "12:30", ".inf" }) do
    local label = "moved " .. text
    local quoted = "'" .. text .. "'"
    local data = parsed("a: " .. quoted .. "\nb: 2")
    data.b = data.a
    eq(yaml.encode(data), "a: " .. quoted .. "\nb: " .. quoted, label .. ": to another key")
    data.a = nil
    eq(yaml.encode(data), "b: " .. quoted, label .. ": the old key gone")
    data = parsed("a: " .. quoted .. "\nm:\n  k: 1")
    data.m.new = data.a
    data.m.list = { data.a }
    eq(
      yaml.encode(data),
      "a: " .. quoted .. "\nm:\n  k: 1\n  list:\n    - " .. quoted .. "\n  new: " .. quoted,
      label .. ": into a nested map and a built list"
    )
    data = parsed("- " .. quoted .. "\n- k: 1")
    data[2].k = data[1]
    eq(yaml.encode(data), "- " .. quoted .. "\n- k: " .. quoted, label .. ": from a list")
  end
  local from_double = parsed('a: "[1]"\nb: 2')
  from_double.b = from_double.a
  eq(yaml.encode(from_double), "a: \"[1]\"\nb: '[1]'", "double quotes count as quoted")
  -- what was read bare stays bare
  local flow = parsed("a: [1]\nb: {x}\nc: 3\nd: yes")
  flow.c, flow.e, flow.f = flow.a, flow.b, flow.d
  eq(yaml.encode(flow), "a: [1]\nb: {x}\nc: [1]\nd: yes\ne: {x}\nf: yes", "bare text moved")
  -- read both ways: a new place cannot tell which one was meant
  local both_ways = "a: '[1]'\nb: [1]\nc: 'on'\nd: on"
  local mixed = roundtrip(both_ways, "both spellings stay")
  mixed.e = mixed.c
  eq(yaml.encode(mixed), both_ways .. "\ne: 'on'", "a YAML 1.1 word is quoted then")
  mixed.e = mixed.a
  holed_at(mixed, 'cannot write "[1]" at e: the document had it both bare and quoted', "mixed")
  -- also in a list that changed and never held the word itself
  local into = parsed("a: 'on'\nd: on\nl:\n- x")
  into.l[2] = into.a
  eq(yaml.encode(into), "a: 'on'\nd: on\nl:\n  - x\n  - 'on'", "mixed, appended to a list")
  local turned = parsed("a: 'on'\nd: on\nl:\n- x\n- y")
  turned.l[2], turned.l.z = turned.a, "q"
  eq(
    yaml.encode(turned),
    "a: 'on'\nd: on\nl:\n  1: x\n  2: 'on'\n  z: q",
    "mixed, into a list that became a map"
  )
  local kept = parsed("a: 'on'\nl:\n- on\n- x")
  kept.l[3] = "new"
  eq(yaml.encode(kept), "a: 'on'\nl:\n  - on\n  - x\n  - new", "the list's own spelling wins")

  -- the depth of the blocks is limited, and what is read can be written back
  local function levels_deep(levels)
    local lines = {}
    for i = 1, levels do
      lines[i] = string.rep(" ", i - 1) .. "k:"
    end
    return table.concat(lines, "\n") .. " 1"
  end
  eq(
    yaml.encode(yaml.simple_parse(levels_deep(200)), { indent = 1 }),
    levels_deep(200),
    "200 levels are read and written"
  )
  local function tree_of(levels, list_at_end)
    local value = list_at_end and { 1 } or { k = 1 }
    for i = 2, levels do
      value = i % 2 == 0 and { value } or { k = value }
    end
    return value
  end
  for _, list_at_end in ipairs({ true, false }) do
    local written, depth_err = yaml.encode(tree_of(200, list_at_end))
    eq(depth_err, nil, "200 built levels are written")
    ok(yaml.simple_parse(written) ~= nil, "and read back")
    written, depth_err = yaml.encode(tree_of(201, list_at_end))
    eq(written, nil, "201 levels give no output")
    ok(tostring(depth_err):find("max nesting depth (200)", 1, true) ~= nil, "and say why")
  end
  -- number keys are read as text, so a sparse map that was read is written back,
  -- while a built one with number keys stays refused and is told the way out
  for label, text in pairs({
    ["one key"] = "2: two",
    ["two keys"] = "2: two%3: c",
    ["below a key"] = "a:%  2: two%  3: c",
    ["a map in a list item"] = "-%  2: two%  3: c",
    ["a compact list map"] = "- 2: two",
    ["a compact list map over lines"] = "- 2: two%  3: c",
    ["a compact list map below a key"] = "l:%  - 2: two%    3: c%  - 4: d",
    ["below a list item's key"] = "- a:%    2: two",
  }) do
    roundtrip((text:gsub("%%", "\n")), "sparse number keys, " .. label)
  end
  local sparse = roundtrip("l:\n  - 2: two\n    3: c", "sparse keys of a compact map")
  eq(sparse.l[1]["2"], "two", "the key is read as text")
  eq(sparse.l[1][2], nil, "and not as a number")
  sparse.l[1]["2"] = "changed"
  eq(yaml.encode(sparse), "l:\n  - 2: changed\n    3: c", "a changed value in a read sparse map")

  local function sparse_refused(value, where, key, label)
    local out, err = yaml.encode(value)
    eq(out, nil, label .. ": no output")
    ok(
      tostring(err):find("at " .. where .. ": item 1 is missing", 1, true) ~= nil,
      label .. ": names the place, got " .. tostring(err)
    )
    ok(
      tostring(err):find('give the keys as text (["' .. key .. '"])', 1, true) ~= nil,
      label .. ": names the way out, got " .. tostring(err)
    )
  end
  sparse_refused({ [2] = "two" }, "the top level", 2, "a sparse map")
  sparse_refused({ a = { [2] = "two", [3] = "c" } }, "a", 3, "a nested sparse map")
  sparse_refused({ l = { { [2] = "two" } } }, "l[1]", 2, "a sparse map in a list item")
  eq(yaml.encode({ ["2"] = "two" }), "2: two", "the way out works")

  refused(levels_deep(201), "deeper than 200 levels is not supported at line 201", "201 levels")
  -- The 20000 levels are 200 MB of blanks, built and read in a Neovim of their own: what that takes stays with a
  -- process, and in the process of the run it made every program a later spec started several times as slow.
  local deep_script = H.tmpfile(".lua")
  vim.fn.writefile({
    "vim.opt.runtimepath:prepend(arg[1])",
    "local lines = {}",
    'for i = 1, 20000 do lines[i] = string.rep(" ", i - 1) .. "k:" end',
    'local data, err = require("lib.lua.yaml").simple_parse(table.concat(lines, "\\n") .. " 1")',
    'io.stdout:write(tostring(data), "|", tostring(err))',
  }, deep_script)
  local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
  local child = vim
    .system(
      { vim.v.progpath, "-n", "-i", "NONE", "-u", "NONE", "--headless", "-l", deep_script, root },
      { text = true }
    )
    :wait(120000)
  vim.fn.delete(deep_script)
  eq(child.code, 0, "no stack overflow: the reader comes back (" .. tostring(child.stderr) .. ")")
  local deep_data, deep_why = (child.stdout or ""):match("^([^|]*)|(.*)$")
  eq(deep_data, "nil", "no stack overflow: refused")
  ok(
    deep_why ~= nil and deep_why:find("at line 201", 1, true) ~= nil,
    "no stack overflow: says why, got " .. tostring(deep_why)
  )
  refused(
    "- a:\n" .. levels_deep(300):gsub("[^\n]+", "    %0"),
    "deeper than 200 levels",
    "below a list item"
  )

  -- flow or tag text that was read bare stays bare at another key, also with a
  -- ': ' or ' #' in it
  for _, text in ipairs({ "{x: 1}", '["x # y"]', "[k: v]", "!u {x: 1}", '!!str "k: v"' }) do
    local data = parsed("a: " .. text .. "\nb: 2")
    data.b = data.a
    eq(yaml.encode(data), "a: " .. text .. "\nb: " .. text, "moved bare " .. text)
    data.a = nil
    eq(yaml.encode(data), "b: " .. text, "moved bare, old key gone " .. text)
    data = parsed("a: " .. text .. "\nm:\n  k: 1")
    data.m.list = { data.a }
    eq(
      yaml.encode(data),
      "a: " .. text .. "\nm:\n  k: 1\n  list:\n    - " .. text,
      "moved bare into a built list " .. text
    )
  end
  -- a quoted one that the encoder writes the same way is still a quoted one
  local quoted_flow = parsed("a: '{x: 1}'\nb: 2")
  quoted_flow.b = quoted_flow.a
  eq(yaml.encode(quoted_flow), "a: '{x: 1}'\nb: '{x: 1}'", "quoted flow text stays quoted")
  local two_ways = roundtrip("a: {x: 1}\nb: '{x: 1}'\nc: 1", "both spellings with a colon")
  two_ways.c = two_ways.a
  holed_at(two_ways, 'cannot write "{x: 1}" at c: the document had it both bare and quoted', "both")

  -- `[1]` and `["1"]` are one key in the text: the document could not be read
  local collided = parsed("m:\n  1: a\n  k: v")
  collided.m[1] = "n"
  holed_at(collided, 'the map at m: two keys are written as "1"', "number and text key")
  holed_at({ [1] = "a", ["1"] = "b" }, 'two keys are written as "1"', "a built map")

  -- every refusal names its place and a way out; following the way out writes the document
  local function says(data, needles, label)
    local out, err = yaml.encode(data)
    eq(out, nil, label .. ": refused")
    for _, needle in ipairs(needles) do
      ok(
        tostring(err):find(needle, 1, true) ~= nil,
        label .. ": " .. needle .. " in " .. tostring(err)
      )
    end
  end
  local function spell(items_of, spellings)
    getmetatable(items_of).__yaml_raw = spellings
  end

  local changed_doc = parsed("v: 1\nl:\n- {x: 1}\n- 1.0")
  table.insert(changed_doc.l, "z")
  says(changed_doc, {
    'cannot write list item 1 "{x: 1}" of the list at l: ',
    "set a new __yaml_raw table on the list's metatable with [1] = { value = the item, text = its YAML spelling }",
  }, "bare flow text in a changed list")
  spell(changed_doc.l, { { value = "{x: 1}", text = "{x: 1}" }, { value = 1, text = "1.0" } })
  eq(yaml.encode(changed_doc), "l:\n  - {x: 1}\n  - 1.0\n  - z\nv: 1", "the way out, bare")
  spell(changed_doc.l, { { value = "{x: 1}", text = "'{x: 1}'" }, { value = 1, text = "1.0" } })
  eq(yaml.encode(changed_doc), "l:\n  - '{x: 1}'\n  - 1.0\n  - z\nv: 1", "the way out, quoted")

  local top = parsed("- x\n- '[1]'")
  table.remove(top, 1)
  says(top, { 'list item 1 "[1]" of the list at the top level: ' }, "a changed list at the top")
  spell(top, { { value = "[1]", text = "'[1]'" } })
  eq(yaml.encode(top), "- '[1]'", "the way out at the top")

  local forms = parsed("v:\n- 1\n- 1.0")
  forms.v[3] = "new"
  says(forms, {
    "cannot write list item 1 of the list at v: ",
    "had 1 in forms that differ; to write it, set a new __yaml_raw table",
    "with [1] = ",
  }, "a number read in two forms")
  spell(forms.v, { { value = 1, text = "1" }, { value = 1, text = "1.0" } })
  eq(yaml.encode(forms), "v:\n  - 1\n  - 1.0\n  - new", "the way out for numbers")

  for label, case in pairs({
    string = { text = "l:\n- '[1]'\n- x", item = "[1]", spelling = "'[1]'", out = "'[1]'" },
    number = { text = "l:\n- 1\n- 1.0", item = 1, spelling = "1", out = "1" },
  }) do
    local turned_map = parsed(case.text)
    turned_map.l.z = "q"
    turned_map.l[2] = "y"
    if case.item == 1 then
      turned_map.l[2] = 1
    end
    says(turned_map, {
      "of the list at l: ",
      "set __yaml_read = nil and a new __yaml_raw table",
      "with [1] = ",
    }, "a list that is a map, " .. label)
    getmetatable(turned_map.l).__yaml_read = nil
    spell(turned_map.l, { { value = case.item, text = case.spelling } })
    local written = yaml.encode(turned_map)
    ok(
      tostring(written):find("l:\n  1: " .. case.out .. "\n", 1, true) == 1,
      "the way out for a map, " .. label .. ": " .. tostring(written)
    )
  end

  local both_places = parsed("a: '[1]'\nb: [1]")
  both_places.m = { k = "[1]" }
  says(both_places, {
    'cannot write "[1]" at m.k: the document had it both bare and quoted; to write it, give ',
    "__yaml_raw[its key or index] = { value = the string, text = its YAML spelling }",
  }, "both ways, in a new table")
  setmetatable(both_places.m, { __yaml_raw = { k = { value = "[1]", text = "'[1]'" } } })
  eq(yaml.encode(both_places), "a: '[1]'\nb: [1]\nm:\n  k: '[1]'", "the way out for both ways")

  says({ [1] = "a", ["1"] = "b" }, { "; rename or remove one of them" }, "two keys")
  says(
    { a = { b = 0 / 0 } },
    { "cannot encode NaN at a.b; give lib.lua.null.NULL or a string" },
    "NaN"
  )
  says({ a = { math.huge } }, { "cannot encode Infinity at a[1]; give " }, "infinity")
  says({ id = 2 ^ 60 }, { "not exact", " at id", "; give it as a string" }, "big integer")
  says(
    { a = { "x\ny" } },
    { "newline in this YAML subset at a[1]; remove the line break" },
    "newline"
  )
  says({ a = "x\1" }, { "control character in this YAML subset at a; remove it" }, "control")
  says({ a = print }, { "of type 'function' at a; give a string" }, "a function")
  says({ a = { ["x\ny"] = 1 } }, { "or control character at a; rename the key" }, "a key")
  local loop = { a = {} }
  loop.a.self = loop.a
  says(loop, { "cannot encode cyclic table at a.self; remove the reference back" }, "a cycle")
  local moved_line = parsed("- a\n- b")
  moved_line[2] = "x\ny"
  says(
    moved_line,
    { "newline in this YAML subset at [2]; remove the line break" },
    "in a changed list"
  )
end
