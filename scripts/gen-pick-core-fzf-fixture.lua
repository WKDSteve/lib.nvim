-- scripts/gen-pick-core-fzf-fixture.lua
--
-- Writes TESTS/fixtures/pick_core_fzf.json: what the real `fzf` answers for a fixed list and a fixed set of
-- queries. TESTS/pick_core_fzf_spec.lua holds lib.nvim.pick.core against these answers, so the spec needs no fzf.
--
-- Run it again only to take over the behaviour of another fzf version (then say so in the commit):
--   nvim -n -i NONE --headless -u NONE -l scripts/gen-pick-core-fzf-fixture.lua <path to fzf>
-- Give the program itself, not a shim that may add options. FZF_DEFAULT_OPTS is emptied for the calls.
--
-- Each query runs in three ways:
--   index    `fzf -f <q> --tiebreak=index`     the order is the score alone (then the order of the input)
--   default  `fzf -f <q>`                      score, then the shorter line
--   path     `fzf -f <q> --scheme=path`        path scores, then the match closest behind the last separator,
--                                              then the shorter line
-- The answers are stored as indices into the list.

local fzf = arg[1]
if not fzf or vim.fn.executable(fzf) ~= 1 then
  io.stderr:write("usage: nvim -l scripts/gen-pick-core-fzf-fixture.lua <path to fzf>\n")
  os.exit(2)
end

-- No two lines are equal (the answers are mapped back by their text), none is empty.
local ITEMS = {
  -- paths
  "lua/lib/nvim/pick/init.lua",
  "lua/lib/nvim/pick/core/init.lua",
  "lua/lib/nvim/pick/core/query.lua",
  "lua/lib/nvim/pick/core/matcher.lua",
  "lua/lib/nvim/pick/core/topk.lua",
  "lua/lib/nvim/pick/fallback.lua",
  "lua/lib/nvim/fs/init.lua",
  "lua/lib/nvim/fs/find_root/init.lua",
  "lua/lib/nvim/ui/kit/picker.lua",
  "lua/lib/nvim/ui/kit/README.md",
  "TESTS/pick_spec.lua",
  "TESTS/pick_core_query_spec.lua",
  "TESTS/run.lua",
  "TESTS/README.md",
  "README.md",
  "LICENSE",
  "docs/modules.md",
  "docs/guides/readme-first.md",
  ".github/workflows/ci.yml",
  ".luacheckrc",
  "init.lua",
  "src/init",
  "a/b/c/d/e/f/init.lua",
  "C:\\Users\\dev\\repos\\lib.nvim\\lua\\lib\\nvim\\pick\\init.lua",
  "C:\\Users\\dev\\repos\\lib.nvim\\README.md",
  "E:/repos/pickers.nvim/lua/pickers/engines/snacks.lua",
  "E:/repos/pickers.nvim/lua/pickers/engines/native.lua",
  "E:/repos/pickers.nvim/lua/pickers/engines/fzf_version.lua",
  "E:/repos/filetree.nvim/lua/filetree/native/view.lua",
  "E:/repos/tasks.nvim/scripts/tasks.lua",
  "E:/repos/tasks-vault/ALL/ROADMAP/tasks/done-list.md",
  -- words and cases
  "FooBar",
  "fooBar",
  "foobar",
  "foo_bar",
  "foo-bar",
  "foo bar",
  "foo.bar",
  "foo/bar",
  "Foo Bar Baz",
  "FOOBAR",
  "barfoo",
  "bar foo",
  "xfoobarx",
  "f o o b a r",
  "fo",
  "f",
  "F",
  "oof",
  "getHTTPResponseCode",
  "get_http_response_code",
  "http2server",
  "version1.2.3",
  "v12",
  "abc123def",
  "ABC",
  "abc",
  "aBc",
  "a b c",
  "axbxc",
  "aabbcc",
  "abcabc",
  "cba",
  -- blanks at the ends, tabs inside
  " leading blank",
  "trailing blank ",
  "  both  ",
  "tab\tinside",
  "\ttab first",
  -- separators of the default scheme
  "key:value",
  "a,b,c",
  "x;y;z",
  "left|right",
  "one, two; three: four | five",
  -- characters the query syntax uses
  "it's",
  "'quoted'",
  "price$",
  "$HOME/bin",
  "^caret",
  "not!bang",
  "!important",
  "a|b",
  "back\\slash",
  "back\\ slash",
  "dollar$ in the middle",
  "ends with dollar$",
  "100%",
  "[brackets]",
  "(parens)",
  "star*",
  "question?",
  -- whole words
  "the init of it",
  "reinit",
  "init_all",
  "pre_init_post",
  "x.init.y",
  "INIT",
  "do init",
  -- beyond ASCII
  "café.md",
  "cafe.md",
  "CAFÉ",
  "Ärger",
  "arger",
  "ärger",
  "naïve approach",
  "naive approach",
  "Straße",
  "strasse",
  "Żółć",
  "zolc",
  "ÉCOLE",
  "école primaire",
  "ecole",
  "Привет мир",
  "привет",
  "ΑΒΓ αβγ",
  "日本語のテキスト",
  "日本",
  "docs/日本語/読み方.md",
  "emoji 😀 smile",
  "😀",
  "mañana por la mañana",
  "manana",
  "Ǆungla",
  "ﬁle",
  "ｆｕｌｌｗｉｄｔｈ",
  -- paths beyond ASCII (the path scheme counts characters, not bytes, up to the last separator)
  "ünï/grüße/zeta_kern.lua",
  "zeta_kern/ünï/grüße.lua",
  "größe/zeta/ünï_kern.lua",
  "日本語/zeta_kern.lua",
  "plain/dir/zeta_kern.lua",
  -- long
  ("ab"):rep(300),
  ("x"):rep(1200) .. "needle" .. ("y"):rep(1200),
  "long/" .. ("deep/"):rep(60) .. "file.lua",
  ("word "):rep(120) .. "end",
  -- repeats and runs
  "aaaa",
  "aaaaaaaaaaaaaaaa",
  "abababab",
  "mississippi",
  "banana",
  "a-b-c-d-e",
  "a_b_c_d_e",
  "a.b.c.d.e",
  "aBcDe",
  "ABCDE",
  "abcde",
  "a1b2c3",
  "123",
  "1 2 3",
  "..",
  "...",
  "./",
  "/",
  "\\",
  "-",
  "_",
}

-- A query is given to fzf as it stands. None starts with `-` (fzf would read an option).
local QUERIES = {
  -- plain
  "init",
  "ini",
  "i",
  "foo",
  "fb",
  "fbr",
  "foobar",
  "abc",
  "ac",
  "a",
  "e",
  "readme",
  "readme md",
  "luainit",
  "pick core",
  "engines/snacks",
  "native view",
  "tasks done",
  "TESTS spec",
  "ftnative",
  "xqzvk",
  "http",
  "hrc",
  "v1",
  "123",
  "a1",
  "aaaa",
  "aaa",
  "ss",
  "issi",
  "ana",
  "abcde",
  "ace",
  "needle",
  "deepfile",
  "wordend",
  "abababababab",
  ".",
  "..",
  "/",
  "\\",
  "_",
  "- ",
  ".md",
  ".lua",
  "lua",
  "md",
  -- smart case
  "Foo",
  "FB",
  "fB",
  "ABC",
  "aBc",
  "INIT",
  "Init",
  "README",
  "Readme",
  "HTTP",
  "getH",
  -- exact
  "'init",
  "'foo",
  "'bar",
  "'fb",
  "'a b",
  "'.lua",
  "'pick/core",
  "'Foo",
  "'o b",
  -- whole word
  "'init'",
  "'foo'",
  "'bar'",
  "'a'",
  "'lua'",
  "'md'",
  "'pick'",
  "'Foo'",
  "'core/init'",
  "'b'",
  -- prefix, suffix, equal
  "^init",
  "^foo",
  "^lua",
  "^E:",
  "^leading",
  "^ leading",
  "^F",
  "^f",
  "lua$",
  "md$",
  "bar$",
  "blank$",
  "blank $",
  "init$",
  "$",
  "'$",
  "dollar$$",
  "^foobar$",
  "^init.lua$",
  "^README.md$",
  "^abc$",
  "^both$",
  "^F$",
  "^f$",
  "^$",
  "^",
  "^^caret",
  -- inverse
  "!lua",
  "!init",
  "!foo !bar",
  "!'fb",
  "!^lua",
  "!md$",
  "!^foobar$",
  "!",
  "!!",
  "!a !e !i !o !u",
  "init !core",
  "lua !pick !fs",
  "!^E: !^C: lua$",
  -- or
  "init | readme",
  "^init | md$",
  "'foo' | 'bar'",
  "lua$ | md$ pick",
  "foo | bar | baz",
  "foo |",
  "| foo",
  "foo | | bar",
  "foo || bar",
  "a | b | c",
  "!lua | md$",
  "md$ | !lua",
  "init | !init",
  "pick ^lua | ^TESTS spec | core",
  "foo | !",
  "|",
  "| |",
  -- quotes and other quirks of the parser
  "'",
  "''",
  "'''",
  "''''",
  "'foo$",
  "'foo'$",
  "'bar'$",
  "!'",
  "!'foo'",
  "!'init'",
  "it's",
  "'it's",
  "'quoted'",
  "''quoted''",
  "^'quoted",
  "price$",
  "price$$",
  "'price$",
  "$HOME",
  "^$HOME",
  "!$",
  "!$$",
  "not!bang",
  "'!important",
  "^!important",
  "a|b",
  "'a|b",
  -- escaped blanks, runs of blanks
  "foo\\ bar",
  "'foo\\ bar",
  "a\\ b\\ c",
  "foo\\  bar",
  "back\\ slash",
  "'back\\\\ slash",
  "trailing\\ ",
  "blank\\ $",
  "  init  ",
  "foo   bar",
  "foo\tbar",
  "tab\tinside",
  "one two three four five",
  -- beyond ASCII
  "cafe",
  "café",
  "CAFÉ",
  "'cafe",
  "^cafe",
  "cafe.md$",
  "arger",
  "ärger",
  "Ärger",
  "Arger",
  "naive",
  "naïve",
  "strasse",
  "straße",
  "zolc",
  "żółć",
  "ecole",
  "école",
  "École",
  "привет",
  "Привет",
  "прв",
  "'мир'",
  "αβγ",
  "ΑΒΓ",
  "日本",
  "日語",
  "'日本語'",
  "読み方",
  "😀",
  "emoji smile",
  "manana",
  "mañana",
  "file",
  "full",
  "ungla",
  "!é",
  "é | ä",
  "zeta",
  "zetakern",
  "kern",
  "ünï",
  "grüße",
  -- long
  ("a"):rep(40),
  ("ab"):rep(150),
  ("x"):rep(600),
  "xneedley",
  ("deep/"):rep(20),
  ("word "):rep(30),
}

local MODES = {
  { name = "index", args = { "--tiebreak=index" } },
  { name = "default", args = {} },
  { name = "path", args = { "--scheme=path" } },
}

local index_of = {}
for i, item in ipairs(ITEMS) do
  assert(item ~= "" and not index_of[item], "duplicate or empty item: " .. item)
  assert(not item:find("[\r\n]"), "an item is one line")
  index_of[item] = i
end

local env = { FZF_DEFAULT_OPTS = "", FZF_DEFAULT_OPTS_FILE = "", FZF_DEFAULT_COMMAND = "" }
local version =
  vim.trim(vim.system({ fzf, "--version" }, { text = true, env = env }):wait().stdout or "")
local stdin = table.concat(ITEMS, "\n") .. "\n"

local cases = {}
for _, query in ipairs(QUERIES) do
  local case = { query = query }
  for _, mode in ipairs(MODES) do
    local cmd = { fzf, "-f", query }
    vim.list_extend(cmd, mode.args)
    -- no text mode: a `\r` would be eaten, and the list is plain UTF-8 anyway
    -- on a busy Windows host a start now and then never comes back: give up after a while and try again
    local r
    for _ = 1, 5 do
      r = vim.system(cmd, { stdin = stdin, env = env, timeout = 30000 }):wait()
      if r.code == 0 or r.code == 1 then
        break
      end
    end
    -- fzf exits with 1 when nothing matches
    assert(r.code == 0 or r.code == 1, ("fzf failed on %q: %s"):format(query, r.stderr or ""))
    local out = {}
    for line in (r.stdout or ""):gmatch("([^\n]*)\n") do
      line = line:gsub("\r$", "")
      out[#out + 1] =
        assert(index_of[line], ("fzf printed a line that is no item: %q"):format(line))
    end
    case[mode.name] = out
  end
  cases[#cases + 1] = case
end

local root = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
local path = root .. "/TESTS/fixtures/pick_core_fzf.json"
local lines = {
  "{",
  ('  "fzf": %s,'):format(vim.json.encode(version)),
  '  "note": "generated by scripts/gen-pick-core-fzf-fixture.lua from the real fzf; do not edit",',
  '  "items": [',
}
for i, item in ipairs(ITEMS) do
  lines[#lines + 1] = "    " .. vim.json.encode(item) .. (i < #ITEMS and "," or "")
end
lines[#lines + 1] = "  ],"
lines[#lines + 1] = '  "cases": ['
for i, case in ipairs(cases) do
  lines[#lines + 1] = ('    { "query": %s,'):format(vim.json.encode(case.query))
  for m, mode in ipairs(MODES) do
    local list = #case[mode.name] > 0 and vim.json.encode(case[mode.name]) or "[]"
    lines[#lines + 1] = ('      "%s": %s%s'):format(mode.name, list, m < #MODES and "," or "")
  end
  lines[#lines + 1] = "    }" .. (i < #cases and "," or "")
end
lines[#lines + 1] = "  ]"
lines[#lines + 1] = "}"
local f = assert(io.open(path, "wb"))
f:write(table.concat(lines, "\n"), "\n")
f:close()
print(("%s: %d items, %d queries, %s"):format(path, #ITEMS, #QUERIES, version))
